import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Translates raw exceptions into clear, user-friendly messages.
String friendlyErrorMessage(
  Object? error, {
  String fallback = 'Something went wrong. Please try again.',
}) {
  if (error == null) return fallback;

  if (error is TimeoutException) {
    return 'The request took too long. Please check your connection and try again.';
  }

  if (error is AuthException) {
    final msg = error.message.toLowerCase();
    if (msg.contains('invalid login') || msg.contains('invalid_credentials')) {
      return 'Incorrect username or password. Please try again.';
    }
    if (msg.contains('expired') || msg.contains('jwt') || msg.contains('session')) {
      return 'Your session has expired. Please sign in again.';
    }
    if (msg.contains('network') || msg.contains('socket') || msg.contains('fetch')) {
      return 'Unable to reach the server. Please check your internet connection.';
    }
    return error.message.isNotEmpty ? error.message : 'Authentication failed. Please sign in again.';
  }

  if (error is PostgrestException) {
    final code = error.code ?? '';
    final msg = error.message.toLowerCase();
    if (code == '23505' || msg.contains('duplicate key')) {
      return 'This record already exists.';
    }
    if (code == '23503' || msg.contains('foreign key')) {
      return 'This item is linked to other records and cannot be modified.';
    }
    if (code == '42501' || msg.contains('row-level security') || msg.contains('permission denied')) {
      return 'You do not have permission to perform this action.';
    }
    if (code == 'PGRST116') {
      return 'The requested item could not be found.';
    }
    return 'Unable to complete the request right now. Please try again.';
  }

  final raw = error.toString();
  final lower = raw.toLowerCase();

  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('network is unreachable') ||
      lower.contains('connection refused') ||
      lower.contains('connection reset') ||
      lower.contains('xmlhttprequest') ||
      lower.contains('clientexception')) {
    return 'No internet connection or the server is unreachable. Please check your network and try again.';
  }

  if (lower.contains('timeout') || lower.contains('timed out')) {
    return 'The connection timed out. Please try again.';
  }

  if (lower.contains('permission') || lower.contains('unauthorized') || lower.contains('403')) {
    return 'You do not have permission to perform this action.';
  }

  if (lower.contains('stack overflow') || lower.contains('assertion failed') || lower.contains('rangeerror')) {
    return 'An unexpected display error occurred. Please refresh or reopen this page.';
  }

  // Strip noisy "Exception: " prefix if the message is already short and readable
  var cleaned = raw.replaceFirst(RegExp(r'^(Exception|Error|StateError):\s*'), '').trim();
  if (cleaned.isEmpty || cleaned.length > 140 || cleaned.contains('\n')) {
    return fallback;
  }
  return cleaned;
}

/// Clean, branded widget shown instead of Flutter's raw red/grey error screen.
class FriendlyErrorView extends StatelessWidget {
  final String title;
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;

  const FriendlyErrorView({
    super.key,
    this.title = 'Something went wrong',
    this.message = 'We ran into an unexpected issue displaying this section. Please try again or refresh the page.',
    this.onRetry,
    this.retryLabel = 'Try Again',
  });

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Material(
        color: const Color(0xFFF8FAFC),
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.05),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        color: const Color(0xFFFEF2F2),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(
                        Icons.error_outline_rounded,
                        color: Color(0xFFDC2626),
                        size: 28,
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: Color(0xFF0F172A),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 13.5,
                        height: 1.45,
                        color: Color(0xFF64748B),
                      ),
                    ),
                    if (onRetry != null) ...[
                      const SizedBox(height: 18),
                      ElevatedButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: Text(retryLabel),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF1E40AF),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
