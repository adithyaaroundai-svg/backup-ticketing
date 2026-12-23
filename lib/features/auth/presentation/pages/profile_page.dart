import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/design_system/design_system.dart';
import '../providers/auth_provider.dart';
import '../../../tickets/presentation/providers/ticket_provider.dart';
import '../../../backup/backup_service.dart';
import '../../../tickets/presentation/providers/table_font_size_provider.dart';
import '../../../../core/design_system/theme/theme_provider.dart';

class ProfilePage extends ConsumerWidget {
  const ProfilePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(authProvider);
    final ticketsAsync = ref.watch(ticketsStreamProvider);
    final isSupport = user?.isSupport == true;

    // Trigger silent background refresh so agent state (avatar, etc.) stays in sync with Supabase
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(authProvider.notifier).refreshCurrentAgent();
    });

    final agentsAsync = ref.watch(agentsListProvider);
    final liveAgent = agentsAsync.maybeWhen(
      data: (list) {
        for (final a in list) {
          if (a['id']?.toString() == user?.id) return a;
        }
        return null;
      },
      orElse: () => null,
    );

    final avatarUrl = (user?.avatarUrl != null && user!.avatarUrl!.trim().isNotEmpty)
        ? user.avatarUrl!.trim()
        : (liveAgent?['avatar_url']?.toString())?.trim();

    return MainLayout(
      currentPath: '/profile',
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const PageHeader(title: 'My Profile', subtitle: 'Account details and how the app looks for you'),
                  const SizedBox(height: 24),
                  Container(
                    decoration: BoxDecoration(
                      color: context.adaptiveCard,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: context.adaptiveBorder),
                      boxShadow: const [
                        BoxShadow(
                          color: AppColors.shadowLight,
                          blurRadius: 10,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(24),
                          child: Row(
                            children: [
                              Stack(
                                clipBehavior: Clip.none,
                                children: [
                                  GestureDetector(
                                    onTap: avatarUrl != null && avatarUrl.isNotEmpty
                                        ? () => _showAvatarPreview(context, avatarUrl)
                                        : null,
                                    child: Container(
                                      width: 72,
                                      height: 72,
                                      decoration: BoxDecoration(
                                        color: Theme.of(context).colorScheme.primary,
                                        borderRadius: BorderRadius.circular(16),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: avatarUrl != null && avatarUrl.isNotEmpty
                                          ? Image.network(
                                              avatarUrl,
                                              fit: BoxFit.cover,
                                              cacheWidth: 200,
                                              cacheHeight: 200,
                                              errorBuilder: (_, __, ___) => const Center(
                                                child: Icon(LucideIcons.user, color: Colors.white, size: 36),
                                              ),
                                              loadingBuilder: (context, child, progress) {
                                                if (progress == null) return child;
                                                return const Center(
                                                  child: SizedBox(
                                                    width: 24,
                                                    height: 24,
                                                    child: CircularProgressIndicator(
                                                      strokeWidth: 2,
                                                      color: Colors.white70,
                                                    ),
                                                  ),
                                                );
                                              },
                                            )
                                          : const Center(
                                              child: Icon(LucideIcons.user, color: Colors.white, size: 36),
                                            ),
                                    ),
                                  ),
                                  Positioned(
                                    right: -6,
                                    bottom: -6,
                                    child: GestureDetector(
                                      onTap: () => _pickAndUploadImage(context, ref),
                                      child: Container(
                                        padding: const EdgeInsets.all(6),
                                        decoration: BoxDecoration(
                                          color: context.adaptiveCard,
                                          shape: BoxShape.circle,
                                          border: Border.all(color: context.adaptiveBorder),
                                          boxShadow: const [BoxShadow(color: AppColors.shadowLight, blurRadius: 4)],
                                        ),
                                        child: Icon(LucideIcons.camera, size: 12, color: context.adaptiveSlate500),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(width: 24),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      user?.fullName ?? 'User',
                                      style: TextStyle(
                                        fontSize: 20,
                                        fontWeight: FontWeight.w700,
                                        color: context.adaptiveSlate900,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Row(
                                      children: [
                                        Text(
                                          '@${user?.username ?? 'user'}',
                                          style: TextStyle(fontSize: 13, color: context.adaptiveSlate500),
                                        ),
                                        const SizedBox(width: 12),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: Text(
                                            user?.role ?? 'Role',
                                            style: TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w600,
                                              color: Theme.of(context).colorScheme.primary,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: context.adaptiveBorder),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                          child: _FieldEditor(
                            label: 'Username',
                            icon: LucideIcons.atSign,
                            currentValue: user?.username ?? '',
                            hint: 'Enter username',
                            onSave: (v) => ref.read(authProvider.notifier).updateUsername(v),
                            successMsg: 'Username updated',
                            errorMsg: 'Failed to update username',
                          ),
                        ),
                        Divider(height: 1, color: context.adaptiveBorder),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                          child: _FieldEditor(
                            label: 'Full name',
                            icon: LucideIcons.user,
                            currentValue: user?.fullName ?? '',
                            hint: 'Enter full name',
                            onSave: (v) => ref.read(authProvider.notifier).updateFullName(v),
                            successMsg: 'Full name updated',
                            errorMsg: 'Failed to update full name',
                          ),
                        ),
                        Divider(height: 1, color: context.adaptiveBorder),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 4),
                          child: _ZohoMailIdEditor(currentZohoMailId: user?.zohoMailId),
                        ),
                      ],
                    ),
                  ),
              if (isSupport) ...[
                const SizedBox(height: 24),
                Text(
                  'My Support Performance',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: context.adaptiveSlate900,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 16),
                AppCard(
                  child: ticketsAsync.when(skipLoadingOnReload: true, skipLoadingOnRefresh: true, 
                    data: (tickets) {
                      final currentUser = user;
                      if (currentUser == null) {
                        return Text(
                          'No agent information available.',
                          style: TextStyle(
                            fontSize: 13,
                            color: context.adaptiveSlate600,
                          ),
                        );
                      }

                      final myTickets = tickets
                          .where((t) => t.assignedTo == currentUser.id)
                          .toList();

                      if (myTickets.isEmpty) {
                        return Text(
                          'No tickets assigned to you yet. Your support stats will appear here once you start working on tickets.',
                          style: TextStyle(
                            fontSize: 13,
                            color: context.adaptiveSlate600,
                          ),
                        );
                      }

                      final now = DateTime.now();
                      final lookbackStart = now.subtract(
                        const Duration(days: 30),
                      );
                      final resolvedStatuses = <String>[
                        'Resolved',
                        'Closed',
                        'BillProcessed',
                      ];

                      final myResolvedLast30d = myTickets.where((t) {
                        if (!resolvedStatuses.contains(t.status)) return false;
                        final updatedAt = t.updatedAt;
                        if (updatedAt == null) return false;
                        return updatedAt.isAfter(lookbackStart);
                      }).toList();

                      final myActive = myTickets
                          .where((t) => !resolvedStatuses.contains(t.status))
                          .length;

                      Duration totalResolution = Duration.zero;
                      for (final t in myResolvedLast30d) {
                        final updatedAt = t.updatedAt;
                        final createdAt = t.createdAt;
                        if (updatedAt != null && createdAt != null) {
                          totalResolution += updatedAt.difference(createdAt);
                        }
                      }

                      double? avgResolutionHours;
                      if (myResolvedLast30d.isNotEmpty) {
                        avgResolutionHours =
                            totalResolution.inMinutes /
                            myResolvedLast30d.length /
                            60.0;
                      }

                      String avgResolutionLabel;
                      if (avgResolutionHours == null) {
                        avgResolutionLabel = '—';
                      } else if (avgResolutionHours >= 48) {
                        final days = avgResolutionHours / 24.0;
                        avgResolutionLabel = '${days.toStringAsFixed(1)} d';
                      } else {
                        avgResolutionLabel =
                            '${avgResolutionHours.toStringAsFixed(1)} h';
                      }

                      bool isResolvedStatus(String status) =>
                          resolvedStatuses.contains(status);

                      final mySlaWarnings = myTickets.where((t) {
                        if (isResolvedStatus(t.status)) return false;
                        final slaDue = t.slaDue;
                        if (slaDue == null) return false;
                        final remainingMinutes = slaDue
                            .difference(now)
                            .inMinutes;
                        return remainingMinutes <= 60;
                      }).length;

                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Based on the last 30 days of ticket activity.',
                            style: TextStyle(
                              fontSize: 12,
                              color: context.adaptiveSlate600,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 12,
                            runSpacing: 12,
                            children: [
                              _SupportProfileStat(
                                label: 'Assigned to me (all time)',
                                value: myTickets.length.toString(),
                              ),
                              _SupportProfileStat(
                                label: 'Active now',
                                value: myActive.toString(),
                              ),
                              _SupportProfileStat(
                                label: 'Resolved (last 30d)',
                                value: myResolvedLast30d.length.toString(),
                              ),
                              _SupportProfileStat(
                                label: 'Avg resolution time',
                                value: avgResolutionLabel,
                              ),
                              _SupportProfileStat(
                                label: 'Response time warnings',
                                value: mySlaWarnings.toString(),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
                    loading: () => const SizedBox(
                      height: 60,
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                    error: (err, _) => Text(
                      'Error loading support metrics: $err',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.error,
                      ),
                    ),
                  ),
                ),
              ],
              if (user?.isAdmin == true) ...[
                const SizedBox(height: 24),
                Text(
                  'Data & Backup',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: context.adaptiveSlate900,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 16),
                _BackupCard(),
              ],
              const SizedBox(height: 24),
              _DisplaySettingsSection(user: user),
              const SizedBox(height: 24),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Security',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: context.adaptiveSlate900,
                    ),
                  ),
                  const SizedBox(height: 12),
                  AppCard(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final isNarrow = constraints.maxWidth < 280;

                        final changePasswordBtn = OutlinedButton.icon(
                          onPressed: () {
                            showDialog(
                              context: context,
                              builder: (_) => const _ChangePasswordDialog(),
                            );
                          },
                          icon: Icon(
                            LucideIcons.lock,
                            size: 16,
                            color: context.adaptiveSlate800,
                          ),
                          label: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'Change Password',
                              maxLines: 1,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                                letterSpacing: -0.2,
                                color: context.adaptiveSlate800,
                              ),
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            backgroundColor: context.isDarkMode
                                ? context.adaptiveSlate100
                                : Colors.white,
                            side: BorderSide(
                              color: context.adaptiveBorder,
                              width: 1.5,
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        );

                        final logoutBtn = OutlinedButton.icon(
                          onPressed: () => ref.read(authProvider.notifier).logout(),
                          icon: const Icon(LucideIcons.logOut, size: 16),
                          label: const FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              'Logout',
                              maxLines: 1,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13.5,
                              ),
                            ),
                          ),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.error,
                            side: BorderSide(
                              color: AppColors.error.withValues(alpha: 0.3),
                            ),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 14,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        );

                        if (isNarrow) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              changePasswordBtn,
                              const SizedBox(height: 10),
                              logoutBtn,
                            ],
                          );
                        }

                        return Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: changePasswordBtn,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              flex: 2,
                              child: logoutBtn,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 100),
            ],
          ),
        ),
      ),
    ),
  ),
);
  }

  void _showAvatarPreview(BuildContext context, String avatarUrl) {
    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        child: Stack(
          children: [
            GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              child: Container(
                color: Colors.black.withValues(alpha: 0.9),
                width: double.infinity,
                height: double.infinity,
              ),
            ),
            Center(
              child: GestureDetector(
                onTap: () => Navigator.of(context).pop(),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.network(
                    avatarUrl,
                    fit: BoxFit.contain,
                    errorBuilder: (context, error, stackTrace) {
                      return Container(
                        width: 300,
                        height: 300,
                        color: context.adaptiveSlate200,
                        child: Icon(
                          LucideIcons.imageOff,
                          size: 48,
                          color: context.adaptiveSlate500,
                        ),
                      );
                    },
                  ),
                ),
              ),
            ),
            Positioned(
              top: 16,
              right: 16,
              child: IconButton(
                icon: Icon(Icons.close, color: Colors.white, size: 28),
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pickAndUploadImage(BuildContext context, WidgetRef ref) async {
    final picker = ImagePicker();
    final XFile? image = await picker.pickImage(
      source: ImageSource.gallery,
    );

    if (image == null) return;

    final user = ref.read(authProvider);
    if (user == null) return;

    try {
      final messenger = ScaffoldMessenger.of(context);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Processing and uploading image...'),
          duration: Duration(seconds: 2),
        ),
      );

      // Read the original image bytes
      final fileBytes = await image.readAsBytes();
      
      // Decode the image
      img.Image? originalImage = img.decodeImage(fileBytes);
      if (originalImage == null) {
        if (!context.mounted) return;
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Failed to process image'),
            backgroundColor: AppColors.error,
          ),
        );
        return;
      }

      // Resize image to max 512px while preserving aspect ratio
      final maxDimension = 512;
      final aspectRatio = originalImage.width / originalImage.height;
      img.Image resizedImage;
      
      if (originalImage.width > originalImage.height) {
        // Landscape: resize width to 512, calculate height
        final newWidth = maxDimension;
        final newHeight = (maxDimension / aspectRatio).round();
        resizedImage = img.copyResize(
          originalImage,
          width: newWidth,
          height: newHeight,
          interpolation: img.Interpolation.linear,
        );
      } else {
        // Portrait: resize height to 512, calculate width
        final newHeight = maxDimension;
        final newWidth = (maxDimension * aspectRatio).round();
        resizedImage = img.copyResize(
          originalImage,
          width: newWidth,
          height: newHeight,
          interpolation: img.Interpolation.linear,
        );
      }

      // Encode as JPEG with 85% quality
      final resizedBytes = img.encodeJpg(resizedImage, quality: 85);

      final fileName = '${user.id}_${DateTime.now().millisecondsSinceEpoch}.jpg';

      final storage = Supabase.instance.client.storage;
      
      // Upload the resized image
      try {
        await storage.from('avatars').uploadBinary(
          fileName,
          resizedBytes,
          fileOptions: const FileOptions(
            contentType: 'image/jpeg',
            upsert: true,
          ),
        );
      } catch (uploadError) {
        if (!context.mounted) return;
        messenger.showSnackBar(
          SnackBar(
            content: Text('Upload failed: $uploadError'),
            backgroundColor: AppColors.error,
          ),
        );
        return;
      }

      final publicUrl = storage.from('avatars').getPublicUrl(fileName);

      final success = await ref.read(authProvider.notifier).updateAvatarUrl(publicUrl);

      if (!context.mounted) return;

      if (success) {
        ref.invalidate(agentsListProvider);
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Profile picture updated successfully'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Failed to update profile picture'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } catch (e) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Error uploading image: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }
}

class _SupportProfileStat extends StatelessWidget {
  final String label;
  final String value;

  const _SupportProfileStat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: context.adaptiveCard,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: context.adaptiveBorder),
        boxShadow: const [
          BoxShadow(
            color: AppColors.shadowLight,
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      constraints: const BoxConstraints(minWidth: 140),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w800,
              color: Theme.of(context).colorScheme.primary,
              letterSpacing: -0.5,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: context.adaptiveSlate600,
            ),
          ),
        ],
      ),
    );
  }
}

class _ChangePasswordDialog extends ConsumerStatefulWidget {
  const _ChangePasswordDialog();

  @override
  ConsumerState<_ChangePasswordDialog> createState() =>
      _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends ConsumerState<_ChangePasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _currentController = TextEditingController();
  final _newController = TextEditingController();
  final _confirmController = TextEditingController();

  bool _isSubmitting = false;

  @override
  void dispose() {
    _currentController.dispose();
    _newController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    final user = ref.read(authProvider);
    if (user == null) {
      Navigator.of(context).pop();
      return;
    }

    final currentPassword = _currentController.text.trim();
    final newPassword = _newController.text.trim();
    final messenger = ScaffoldMessenger.of(context);

    setState(() => _isSubmitting = true);

    try {
      final client = Supabase.instance.client;
      final response = await client.rpc(
        'change_agent_password',
        params: {
          'p_agent_id': user.id,
          'p_current_password': currentPassword,
          'p_new_password': newPassword,
        },
      );

      if (!mounted) return;

      final success = response is Map && (response['success'] == true);
      if (success) {
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Password updated successfully'),
            backgroundColor: AppColors.success,
          ),
        );
        Navigator.of(context).pop();
      } else {
        final message = (response is Map && response['message'] is String)
            ? response['message'] as String
            : 'Failed to change password. Please check your current password.';
        messenger.showSnackBar(
          SnackBar(content: Text(message), backgroundColor: AppColors.error),
        );
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text('Error changing password: $e'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Change Password',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate900,
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _currentController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Current password',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Please enter your current password';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _newController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'New password',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Please enter a new password';
                    }
                    if (value.length < 6) {
                      return 'Password should be at least 6 characters';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _confirmController,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Confirm new password',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return 'Please confirm your new password';
                    }
                    if (value != _newController.text) {
                      return 'Passwords do not match';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: _isSubmitting
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    AppButton(
                      label: _isSubmitting ? 'Saving...' : 'Update Password',
                      icon: LucideIcons.check,
                      onPressed: _isSubmitting ? null : _submit,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FieldEditor extends StatefulWidget {
  final String label;
  final IconData icon;
  final String currentValue;
  final String hint;
  final Future<bool> Function(String) onSave;
  final String successMsg;
  final String errorMsg;

  const _FieldEditor({
    required this.label,
    required this.icon,
    required this.currentValue,
    required this.hint,
    required this.onSave,
    required this.successMsg,
    required this.errorMsg,
  });

  @override
  State<_FieldEditor> createState() => _FieldEditorState();
}

class _FieldEditorState extends State<_FieldEditor> {
  late final TextEditingController _ctrl;
  bool _editing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(text: widget.currentValue);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = _ctrl.text.trim();
    if (value.isEmpty) return;
    setState(() => _saving = true);
    final success = await widget.onSave(value);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (success) _editing = false;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(success ? widget.successMsg : widget.errorMsg),
        backgroundColor: success ? AppColors.success : AppColors.error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final valueStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: widget.currentValue.isNotEmpty ? context.adaptiveSlate900 : context.adaptiveSlate400,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(widget.icon, size: 16, color: Theme.of(context).colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(widget.label, style: TextStyle(fontSize: 12, color: context.adaptiveSlate500, fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                if (_editing)
                  TextField(
                    controller: _ctrl,
                    autofocus: true,
                    style: TextStyle(fontSize: 14, color: context.adaptiveSlate900),
                    decoration: InputDecoration(
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: const OutlineInputBorder(),
                      hintText: widget.hint,
                    ),
                    onSubmitted: (_) => _save(),
                  )
                else
                  Text(
                    widget.currentValue.isNotEmpty ? widget.currentValue : 'Not set',
                    style: valueStyle,
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_editing)
            _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(LucideIcons.check, size: 18, color: AppColors.success),
                        onPressed: _save,
                        tooltip: 'Save',
                      ),
                      IconButton(
                        icon: Icon(LucideIcons.x, size: 18, color: context.adaptiveSlate400),
                        onPressed: () {
                          _ctrl.text = widget.currentValue;
                          setState(() => _editing = false);
                        },
                        tooltip: 'Cancel',
                      ),
                    ],
                  )
          else
            IconButton(
              icon: Icon(LucideIcons.pencil, size: 16, color: context.adaptiveSlate400),
              onPressed: () => setState(() => _editing = true),
              tooltip: 'Edit ${widget.label}',
            ),
        ],
      ),
    );
  }
}

class _TeamsUserIdEditor extends ConsumerStatefulWidget {
  final String? currentTeamsUserId;
  const _TeamsUserIdEditor({this.currentTeamsUserId});

  @override
  ConsumerState<_TeamsUserIdEditor> createState() => _TeamsUserIdEditorState();
}

class _TeamsUserIdEditorState extends ConsumerState<_TeamsUserIdEditor> {
  late final TextEditingController _ctrl;
  bool _editing = false;
  bool _saving = false;
  late String _displayValue;

  @override
  void initState() {
    super.initState();
    _displayValue = widget.currentTeamsUserId ?? '';
    _ctrl = TextEditingController(text: _displayValue);
  }

  @override
  void didUpdateWidget(_TeamsUserIdEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentTeamsUserId != widget.currentTeamsUserId) {
      _displayValue = widget.currentTeamsUserId ?? '';
      if (!_editing) {
        _ctrl.text = _displayValue;
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = _ctrl.text.trim();
    if (value.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a Teams User ID'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    final success = await ref.read(authProvider.notifier).updateTeamsUserId(value);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (success) {
        _editing = false;
        _displayValue = value;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(success ? 'Teams User ID updated' : 'Failed to update Teams User ID'),
        backgroundColor: success ? AppColors.success : AppColors.error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          'Teams User ID',
          style: TextStyle(fontSize: 14, color: context.adaptiveSlate500),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: _editing
              ? Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _ctrl,
                        autofocus: true,
                        style: TextStyle(fontSize: 14, color: context.adaptiveSlate900),
                        decoration: const InputDecoration(
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                          border: OutlineInputBorder(),
                          hintText: 'e.g. user@org.onmicrosoft.com',
                        ),
                        onSubmitted: (_) => _save(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (_saving)
                      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    else ...[
                      IconButton(
                        icon: Icon(LucideIcons.check, size: 18, color: AppColors.success),
                        onPressed: _save,
                        tooltip: 'Save',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        icon: Icon(LucideIcons.x, size: 18, color: context.adaptiveSlate400),
                        onPressed: () {
                          _ctrl.text = _displayValue;
                          setState(() => _editing = false);
                        },
                        tooltip: 'Cancel',
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(),
                      ),
                    ],
                  ],
                )
              : Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Flexible(
                      child: Text(
                        _displayValue.isNotEmpty ? _displayValue : 'Not set',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w500,
                          color: _displayValue.isNotEmpty
                              ? context.adaptiveSlate900
                              : context.adaptiveSlate400,
                        ),
                        textAlign: TextAlign.right,
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: Icon(LucideIcons.pencil, size: 14, color: context.adaptiveSlate400),
                      onPressed: () => setState(() => _editing = true),
                      tooltip: 'Edit Teams User ID',
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _ZohoMailIdEditor extends ConsumerStatefulWidget {
  final String? currentZohoMailId;
  const _ZohoMailIdEditor({this.currentZohoMailId});

  @override
  ConsumerState<_ZohoMailIdEditor> createState() => _ZohoMailIdEditorState();
}

class _ZohoMailIdEditorState extends ConsumerState<_ZohoMailIdEditor> {
  late final TextEditingController _ctrl;
  bool _editing = false;
  bool _saving = false;
  late String _displayValue;

  @override
  void initState() {
    super.initState();
    _displayValue = widget.currentZohoMailId ?? '';
    _ctrl = TextEditingController(text: _displayValue);
  }

  @override
  void didUpdateWidget(_ZohoMailIdEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.currentZohoMailId != widget.currentZohoMailId) {
      _displayValue = widget.currentZohoMailId ?? '';
      if (!_editing) {
        _ctrl.text = _displayValue;
      }
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final value = _ctrl.text.trim();
    if (value.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a Zoho Mail ID'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    setState(() => _saving = true);
    final success = await ref.read(authProvider.notifier).updateZohoMailId(value);
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (success) {
        _editing = false;
        _displayValue = value;
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(success ? 'Zoho Mail ID updated' : 'Failed to update Zoho Mail ID'),
        backgroundColor: success ? AppColors.success : AppColors.error,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hasValue = _displayValue.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(LucideIcons.mail, size: 16, color: Theme.of(context).colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Zoho Mail ID', style: TextStyle(fontSize: 12, color: context.adaptiveSlate500, fontWeight: FontWeight.w500)),
                const SizedBox(height: 2),
                if (_editing)
                  TextField(
                    controller: _ctrl,
                    autofocus: true,
                    keyboardType: TextInputType.emailAddress,
                    style: TextStyle(fontSize: 14, color: context.adaptiveSlate900),
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      border: OutlineInputBorder(),
                      hintText: 'e.g. name@company.com',
                    ),
                    onSubmitted: (_) => _save(),
                  )
                else
                  Text(
                    hasValue ? _displayValue : 'Not set',
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: hasValue ? context.adaptiveSlate900 : context.adaptiveSlate400,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_editing)
            _saving
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        icon: const Icon(LucideIcons.check, size: 18, color: AppColors.success),
                        onPressed: _save,
                        tooltip: 'Save',
                      ),
                      IconButton(
                        icon: Icon(LucideIcons.x, size: 18, color: context.adaptiveSlate400),
                        onPressed: () {
                          _ctrl.text = _displayValue;
                          setState(() => _editing = false);
                        },
                        tooltip: 'Cancel',
                      ),
                    ],
                  )
          else
            IconButton(
              icon: Icon(LucideIcons.pencil, size: 16, color: context.adaptiveSlate400),
              onPressed: () => setState(() => _editing = true),
              tooltip: 'Edit Zoho Mail ID',
            ),
        ],
      ),
    );
  }
}

class _ColorSelector extends ConsumerStatefulWidget {
  final String? currentHex;
  const _ColorSelector({this.currentHex});

  @override
  ConsumerState<_ColorSelector> createState() => _ColorSelectorState();
}

class _ColorSelectorState extends ConsumerState<_ColorSelector> {
  static const _colors = [
    '#3B82F6', // Blue
    '#10B981', // Green
    '#F59E0B', // Emerald
    '#EF4444', // Red
    '#8B5CF6', // Purple
    '#EC4899', // Pink
    '#F97316', // Orange
    '#6366F1', // Violet
  ];

  bool _isSaving = false;

  void _onColorSelected(String hex) async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    
    final success = await ref.read(authProvider.notifier).updateDisplayColor(hex);
    
    if (mounted) {
      setState(() => _isSaving = false);
      if (success) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Display color updated'),
            backgroundColor: AppColors.success,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Failed to update display color'),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }
  }

  Color _hexToColor(String hex) {
    final buffer = StringBuffer();
    if (hex.length == 6 || hex.length == 7) buffer.write('ff');
    buffer.write(hex.replaceFirst('#', ''));
    return Color(int.parse(buffer.toString(), radix: 16));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              'Display Color',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: context.adaptiveSlate500,
              ),
            ),
            if (_isSaving)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          children: _colors.map((hex) {
            final isSelected = widget.currentHex?.toLowerCase() == hex.toLowerCase();
            final color = _hexToColor(hex);

            return InkWell(
              onTap: () => _onColorSelected(hex),
              borderRadius: BorderRadius.circular(20),
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                  border: isSelected
                      ? Border.all(color: context.adaptiveSlate900, width: 3)
                      : null,
                  boxShadow: [
                    if (isSelected)
                      BoxShadow(
                        color: color.withValues(alpha: 0.4),
                        blurRadius: 8,
                        offset: const Offset(0, 4),
                      ),
                  ],
                ),
                child: isSelected
                    ? Icon(LucideIcons.check, color: Colors.white, size: 20)
                    : null,
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

// ── Backup Card ────────────────────────────────────────────────────────────────

class _BackupCard extends ConsumerStatefulWidget {
  @override
  ConsumerState<_BackupCard> createState() => _BackupCardState();
}

class _BackupCardState extends ConsumerState<_BackupCard> {
  bool _isRunning = false;
  bool _isDriveRunning = false;
  bool _includeMedia = true;
  String? _progressStatus;
  String? _lastResultMessage;
  bool _lastWasSuccess = false;

  String _formatBackupTime(DateTime? dt) {
    if (dt == null) return 'Never';
    final now = DateTime.now();
    final diff = now.difference(dt);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago  (${DateFormat('hh:mm a').format(dt)})';
    return DateFormat('MMM d, yyyy  hh:mm a').format(dt);
  }

  Future<void> _runGoogleDriveBackup() async {
    final user = ref.read(authProvider);
    if (user == null) return;

    setState(() {
      _isDriveRunning = true;
      _progressStatus = 'Starting backup...';
      _lastResultMessage = null;
    });

    final result = await createGoogleDriveBackup(
      agentId: user.id,
      agentName: user.fullName,
      agentRole: user.role,
      includeMedia: _includeMedia,
      onProgress: (status) {
        if (mounted) {
          setState(() => _progressStatus = status);
        }
      },
    );

    ref.invalidate(lastBackupTimeProvider);

    if (!mounted) return;

    setState(() {
      _isDriveRunning = false;
      _progressStatus = null;
      _lastWasSuccess = result.success;
      if (result.success) {
        final counts = result.stats?['counts'] as Map<String, dynamic>?;
        final summary = counts != null
            ? '\n• Tickets: ${counts['tickets'] ?? 0}\n• Customers: ${counts['customers'] ?? 0}\n• Global Pipeline: ${counts['leads_global_pipeline'] ?? 0}\n• Private Pipeline: ${counts['leads_private_pipeline'] ?? 0}\n• Deals: ${counts['deals_sales_pipeline'] ?? 0}\n• Chat Messages: ${counts['chat_messages_total'] ?? 0}\n• Media Downloaded: ${counts['media_files_downloaded'] ?? 0}'
            : '';
        _lastResultMessage = 'Successfully backed up to Google Drive:\n${result.filePath}$summary';
      } else {
        _lastResultMessage = 'Google Drive Error:\n${result.error}';
      }
    });
  }

  Future<void> _runBackup() async {
    final user = ref.read(authProvider);
    if (user == null) return;

    setState(() {
      _isRunning = true;
      _progressStatus = 'Starting backup...';
      _lastResultMessage = null;
    });

    final result = await createLocalBackup(
      agentId: user.id,
      agentName: user.fullName,
      agentRole: user.role,
      includeMedia: _includeMedia,
      onProgress: (status) {
        if (mounted) {
          setState(() => _progressStatus = status);
        }
      },
    );

    ref.invalidate(lastBackupTimeProvider);

    if (!mounted) return;

    setState(() {
      _isRunning = false;
      _progressStatus = null;
      _lastWasSuccess = result.success;
      if (result.success) {
        final counts = result.stats?['counts'] as Map<String, dynamic>?;
        final summary = counts != null
            ? '\n• Tickets: ${counts['tickets'] ?? 0}\n• Customers: ${counts['customers'] ?? 0}\n• Global Pipeline: ${counts['leads_global_pipeline'] ?? 0}\n• Private Pipeline: ${counts['leads_private_pipeline'] ?? 0}\n• Deals: ${counts['deals_sales_pipeline'] ?? 0}\n• Chat Messages: ${counts['chat_messages_total'] ?? 0}\n• Media Downloaded: ${counts['media_files_downloaded'] ?? 0}'
            : '';
        _lastResultMessage = 'Saved to:\n${result.filePath}$summary';
      } else {
        _lastResultMessage = 'Error: ${result.error}';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final lastBackupAsync = ref.watch(lastBackupTimeProvider);
    final isWorking = _isDriveRunning || _isRunning;

    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Header row
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Icon(
                  LucideIcons.cloudUpload,
                  size: 18,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Complete CRM Cloud Backup',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: context.adaptiveSlate900,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Full backup of pipelines, media, tickets, chat & dev CRM.',
                      style: TextStyle(fontSize: 12, color: context.adaptiveSlate500),
                    ),
                  ],
                ),
              ),
            ],
          ),

          const SizedBox(height: 16),
          Divider(height: 1),
          const SizedBox(height: 14),

          // Last backup row
          Row(
            children: [
              Icon(LucideIcons.clock, size: 14, color: context.adaptiveSlate400),
              const SizedBox(width: 6),
              Text(
                'Last backup: ',
                style: TextStyle(fontSize: 13, color: context.adaptiveSlate500),
              ),
              lastBackupAsync.when(
                data: (dt) => Text(
                  _formatBackupTime(dt),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.adaptiveSlate700,
                  ),
                ),
                loading: () => const SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
                error: (_, __) => Text('Unknown',
                    style: TextStyle(fontSize: 13, color: context.adaptiveSlate500)),
              ),
            ],
          ),

          const SizedBox(height: 14),

          // Media Toggle Option
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: context.adaptiveSlate100.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: context.adaptiveSlate200),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.image, size: 16, color: Theme.of(context).colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Include Media Attachments',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: context.adaptiveSlate800,
                        ),
                      ),
                      Text(
                        'Images, videos, audio notes & proposal PDFs',
                        style: TextStyle(fontSize: 10, color: context.adaptiveSlate500),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: _includeMedia,
                  onChanged: isWorking ? null : (val) => setState(() => _includeMedia = val),
                  activeTrackColor: Theme.of(context).colorScheme.primary,
                ),
              ],
            ),
          ),

          const SizedBox(height: 12),

          // What's included note
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.adaptiveSlate50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: context.adaptiveSlate200),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Includes:',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate600,
                  ),
                ),
                const SizedBox(height: 4),
                _includeRow(LucideIcons.gitFork, 'Sales Pipeline (Global & Private Leads, Deals)'),
                _includeRow(LucideIcons.ticket, 'All Tickets, Comments & Voice Notes'),
                _includeRow(LucideIcons.users, 'Customers & Contacts'),
                _includeRow(LucideIcons.messageSquare, 'Chat History (Global, DMs & Channels)'),
                _includeRow(LucideIcons.code, 'Developer CRM (Tasks, Work Items & Clients)'),
                _includeRow(LucideIcons.fileText, 'Proposals, Articles & Quick Templates'),
                if (_includeMedia)
                  _includeRow(LucideIcons.film, 'Media Binary Files (Images, Videos, Audio & PDFs)'),
              ],
            ),
          ),

          const SizedBox(height: 16),

          // Live Progress status
          if (isWorking && _progressStatus != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.indigo.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.indigo.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _progressStatus!,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: Colors.indigo,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Result message
          if (_lastResultMessage != null && !isWorking) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: _lastWasSuccess
                    ? AppColors.success.withValues(alpha: 0.08)
                    : AppColors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: _lastWasSuccess
                      ? AppColors.success.withValues(alpha: 0.3)
                      : AppColors.error.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _lastWasSuccess ? LucideIcons.checkCircle : LucideIcons.alertCircle,
                    size: 16,
                    color: _lastWasSuccess ? AppColors.success : AppColors.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _lastResultMessage!,
                      style: TextStyle(
                        fontSize: 12,
                        color: _lastWasSuccess ? AppColors.success : AppColors.error,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
          ],

          // Buttons
          Column(
            children: [
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: isWorking ? null : _runGoogleDriveBackup,
                  icon: _isDriveRunning
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                          ),
                        )
                      : const Icon(LucideIcons.cloudUpload, size: 16),
                  label: Text(_isDriveRunning ? 'Uploading to Drive...' : 'Backup to Google Drive'),
                  style: FilledButton.styleFrom(
                    backgroundColor: Colors.indigo.shade600,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: isWorking ? null : _runBackup,
                  icon: _isRunning
                      ? SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(Theme.of(context).colorScheme.primary),
                          ),
                        )
                      : const Icon(LucideIcons.download, size: 16),
                  label: Text(_isRunning ? 'Creating backup...' : 'Download Local Backup (.ZIP)'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _includeRow(IconData icon, String label) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          Icon(icon, size: 12, color: context.adaptiveSlate400),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12, color: context.adaptiveSlate600),
            ),
          ),
        ],
      ),
    );
  }
}

class _ThemeSelector extends ConsumerWidget {
  const _ThemeSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentTheme = ref.watch(themeProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              LucideIcons.palette,
              size: 20,
              color: context.adaptiveSlate500,
            ),
            const SizedBox(width: 8),
            Text(
              'App Theme',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: context.adaptiveSlate900,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: AppThemeType.values.map((type) {
            return _buildThemeOption(
              context: context,
              title: type.displayName,
              type: type,
              currentTheme: currentTheme,
              onSelect: () => ref.read(themeProvider.notifier).setTheme(type),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _buildThemeOption({
    required BuildContext context,
    required String title,
    required AppThemeType type,
    required AppThemeType currentTheme,
    required VoidCallback onSelect,
  }) {
    final isSelected = type == currentTheme;
    final primaryColor = Theme.of(context).colorScheme.primary;
    
    return InkWell(
      onTap: onSelect,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: isSelected ? primaryColor.withValues(alpha: 0.1) : context.adaptiveCard,
          border: Border.all(
            color: isSelected ? primaryColor : context.adaptiveSlate200,
            width: 2,
          ),
          borderRadius: BorderRadius.circular(12),
          boxShadow: isSelected ? [
            BoxShadow(
              color: primaryColor.withValues(alpha: 0.15),
              blurRadius: 10,
              offset: const Offset(0, 4),
            )
          ] : [],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isSelected ? LucideIcons.checkCircle2 : LucideIcons.circle,
              size: 20,
              color: isSelected ? primaryColor : context.adaptiveSlate400,
            ),
            const SizedBox(width: 10),
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: type.previewColors,
                ),
                border: Border.all(
                  color: context.adaptiveSlate300,
                  width: 1,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              title,
              style: TextStyle(
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                color: isSelected ? primaryColor : context.adaptiveSlate700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FontStyleSelector extends ConsumerWidget {
  const _FontStyleSelector();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentFont = ref.watch(fontStyleProvider);
    final primaryColor = Theme.of(context).colorScheme.primary;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              LucideIcons.type,
              size: 20,
              color: context.adaptiveSlate500,
            ),
            const SizedBox(width: 8),
            Text(
              'Font Style',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: context.adaptiveSlate900,
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: AppFontStyle.values.map((style) {
            final isSelected = style == currentFont;
            return InkWell(
              onTap: () => ref.read(fontStyleProvider.notifier).setFontStyle(style),
              borderRadius: BorderRadius.circular(12),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: isSelected
                      ? primaryColor.withValues(alpha: 0.1)
                      : context.adaptiveCard,
                  border: Border.all(
                    color: isSelected ? primaryColor : context.adaptiveSlate200,
                    width: 2,
                  ),
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: primaryColor.withValues(alpha: 0.15),
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ]
                      : [],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isSelected ? LucideIcons.checkCircle2 : LucideIcons.circle,
                      size: 20,
                      color: isSelected ? primaryColor : context.adaptiveSlate400,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      style.displayName,
                      style: style.previewTextStyle(
                        fontSize: 14,
                        fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                        color: isSelected ? primaryColor : context.adaptiveSlate700,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _DisplaySettingsSection extends ConsumerStatefulWidget {
  final dynamic user;
  const _DisplaySettingsSection({required this.user});
  
  @override
  ConsumerState<_DisplaySettingsSection> createState() => _DisplaySettingsSectionState();
}

class _DisplaySettingsSectionState extends ConsumerState<_DisplaySettingsSection> {
  bool _expanded = false;
  
  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _expanded = !_expanded),
          borderRadius: BorderRadius.circular(12),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: context.adaptiveCard,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.adaptiveSlate200),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(LucideIcons.palette, size: 16, color: Theme.of(context).colorScheme.primary),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Display Settings',
                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: context.adaptiveSlate900),
                      ),
                      Text(
                        'Theme, font style, and table text size',
                        style: TextStyle(fontSize: 12, color: context.adaptiveSlate500),
                      ),
                    ],
                  ),
                ),
                Icon(
                  _expanded ? LucideIcons.chevronUp : LucideIcons.chevronDown,
                  color: context.adaptiveSlate500,
                ),
              ],
            ),
          ),
        ),
        if (_expanded) ...[
          const SizedBox(height: 16),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Display Color hidden for now
                // _ColorSelector(currentHex: widget.user?.displayColor),
                // const Divider(height: 32),
                const _ThemeSelector(),
                const Divider(height: 32),
                const _FontStyleSelector(),
                const Divider(height: 32),
                Text(
                  'Ticket Table Font Size',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: context.adaptiveSlate800,
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text('A', style: TextStyle(fontSize: 12, color: context.adaptiveSlate500)),
                    Expanded(
                      child: Slider(
                        value: ref.watch(tableFontSizeProvider),
                        min: 0.8,
                        max: 1.5,
                        divisions: 7,
                        label: '${(ref.watch(tableFontSizeProvider) * 100).toInt()}%',
                        activeColor: Theme.of(context).colorScheme.primary,
                        inactiveColor: context.isDarkMode ? Colors.white.withValues(alpha: 0.2) : context.adaptiveSlate200,
                        onChanged: (val) {
                           ref.read(tableFontSizeProvider.notifier).setScale(val);
                        },
                      ),
                    ),
                    Text('A', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: context.adaptiveSlate500)),
                  ],
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
