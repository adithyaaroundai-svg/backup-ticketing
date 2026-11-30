import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/design_system/theme/app_theme.dart';
import 'core/design_system/theme/app_colors.dart';
import 'core/design_system/theme/theme_provider.dart';
import 'core/error/friendly_error.dart';
import 'features/dashboard/presentation/pages/agent_dashboard_page.dart';
import 'features/dashboard/presentation/pages/admin_dashboard_page.dart';
import 'features/chat/presentation/pages/global_chat_page.dart';
import 'features/chat/presentation/pages/sales_chat_page.dart';
import 'features/chat/presentation/pages/mobile_app_sales_page.dart';
import 'features/chat/presentation/pages/all_aroundtally_chat_page.dart';
import 'features/chat/presentation/pages/custom_channel_chat_page.dart';
import 'features/customer_channel/presentation/pages/customer_channel_page.dart';
import 'features/sales/presentation/pages/leads_page.dart';
import 'features/chat/presentation/pages/direct_message_page.dart';
import 'features/auth/presentation/pages/login_page.dart';
import 'features/auth/presentation/pages/profile_page.dart';
import 'features/auth/presentation/pages/add_user_page.dart';
import 'features/auth/presentation/pages/users_page.dart';
import 'features/auth/presentation/pages/reset_password_new_page.dart';
import 'features/auth/presentation/pages/reset_password_verify_page.dart';
import 'features/auth/presentation/pages/admin_signup_email_verify_page.dart';
import 'features/auth/presentation/pages/admin_signup_details_page.dart';
import 'features/auth/presentation/providers/auth_provider.dart';
import 'features/tickets/presentation/providers/ticket_provider.dart';
import 'features/tickets/presentation/pages/ticket_detail_page.dart';
import 'features/tickets/presentation/pages/tickets_page.dart';
import 'features/tickets/presentation/pages/bills_page.dart';
import 'features/deals/presentation/pages/deals_tracker_page.dart';
import 'features/customers/presentation/pages/customers_page.dart';
import 'features/customers/presentation/pages/amc_reminder_page.dart';
import 'features/customers/presentation/pages/customer_detail_page.dart';
import 'features/customers/presentation/pages/add_customer_page.dart';
import 'features/customers/presentation/pages/edit_customer_page.dart';
import 'features/customers/presentation/widgets/customer_history_sheet.dart';
import 'features/dashboard/presentation/pages/support_dashboard_page.dart';
import 'features/tickets/presentation/pages/past_tickets_page.dart';
import 'features/sales/presentation/pages/sales_opportunity_page.dart';
import 'features/sales/presentation/pages/sales_dashboard_page.dart';
import 'features/dashboard/presentation/pages/reports_page.dart';
import 'features/dashboard/presentation/pages/revenue_page.dart';
import 'features/dashboard/presentation/pages/app_settings_page.dart';
import 'features/productivity/presentation/pages/notifications_page.dart';
import 'features/calls/presentation/pages/call_history_page.dart';
import 'features/productivity/presentation/pages/deals_page.dart';
import 'features/dashboard/presentation/providers/app_settings_provider.dart';
import 'features/sales/presentation/pages/proposal_generator_page.dart';
import 'features/sales/presentation/pages/private_leads_page.dart';
import 'features/tickets/presentation/pages/ticket_alerts_page.dart';
import 'features/developer_crm/presentation/dev_crm_app.dart';
import 'features/leaves/presentation/pages/leaves_page.dart';

import 'core/services/local_notification_service.dart';
import 'core/widgets/app_update_gate.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'features/chat/data/local/hive_chat_message.dart';
import 'package:ticketing_system/core/design_system/layout/main_layout.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:ticketing_system/firebase_options.dart';
import 'package:ticketing_system/core/services/push_notification_service.dart';
import 'features/chat/presentation/providers/chat_provider.dart';
import 'core/services/global_chat_notification_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Show a friendly card instead of Flutter's raw red error screen while keeping
  // full technical details in the developer console.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    debugPrint('UI Error caught by ErrorWidget.builder: ${details.exceptionAsString()}');
    return FriendlyErrorView(
      title: 'Something went wrong',
      message: friendlyErrorMessage(
        details.exception,
        fallback: 'We ran into a display issue on this screen. Please refresh or go back and try again.',
      ),
    );
  };
  
  // Pre-initialize LucideIcons on the top-level stack frame so DDC on Flutter Web
  // does not exceed browser call stack depth when lazily loading its thousands of getters deep in widget trees.
  try {
    final _ = LucideIcons.sparkles;
  } catch (_) {}

  try {
    await dotenv.load(fileName: ".env");
  } catch (e) {
    debugPrint("Could not load .env file: $e");
  }
  
  // Initialize Hive
  try {
    await Hive.initFlutter();
    Hive.registerAdapter(HiveChatMessageAdapter());
    await Hive.openBox<HiveChatMessage>('chat_messages_cache');
    await Hive.openBox<String>('chat_cache_meta');
  } catch (e) {
    debugPrint("Hive init error, resetting boxes: $e");
    try {
      await Hive.deleteBoxFromDisk('chat_messages_cache');
      await Hive.deleteBoxFromDisk('chat_cache_meta');
      await Hive.openBox<HiveChatMessage>('chat_messages_cache');
      await Hive.openBox<String>('chat_cache_meta');
    } catch (_) {}
  }

  // Initialize Supabase
  await Supabase.initialize(
    url: 'https://ybmxpmsiihtasyjwxtol.supabase.co',
    anonKey:
        'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InlibXhwbXNpaWh0YXN5and4dG9sIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzE5MDExNTEsImV4cCI6MjA4NzQ3NzE1MX0.dOoJWDf4j_etF0NTq4uuaVG47e0y_pDe-AdgDRhWI68',
  );

  // Initialize notifications asynchronously so runApp() starts immediately
  // and does not get stuck on Android/iOS native splash screen
  Future.microtask(() async {
    try {
      await LocalNotificationService.init();
    } catch (e) {
      debugPrint("LocalNotificationService init error: $e");
    }

    try {
      if (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)) {
        await Firebase.initializeApp(
          options: DefaultFirebaseOptions.currentPlatform,
        );
        await PushNotificationService().init();
      }
    } catch (e) {
      debugPrint("Firebase init error: $e");
    }
  });



  final container = ProviderContainer();
  
  // Listen for Supabase Auth changes (like the background login completing after app reload)
  // and invalidate the key dashboard providers so they fetch data securely instead of staying empty.
  Supabase.instance.client.auth.onAuthStateChange.listen((data) {
    final token = data.session?.accessToken;
    if (token != null && token.isNotEmpty) {
      try {
        Supabase.instance.client.realtime.setAuth(token);
      } catch (e) {
        debugPrint('Error setting realtime auth: $e');
      }
    }

    if (data.event == AuthChangeEvent.signedIn || data.event == AuthChangeEvent.tokenRefreshed) {
      // Invalidate the critical streams so they re-fetch securely now that we're authenticated
      container.invalidate(rawTicketsStreamProvider);
      container.invalidate(rawAllTicketsStreamProvider);
      container.invalidate(ticketStatsProvider);

      final openChannel = container.read(currentOpenChannelProvider);
      if (openChannel != null && container.exists(chatStreamProvider(openChannel))) {
        container.read(chatStreamProvider(openChannel).notifier).softRefresh();
      }

      final openPartner = container.read(currentOpenConversationProvider);
      if (openPartner != null && container.exists(dmStreamProvider(openPartner))) {
        container.read(dmStreamProvider(openPartner).notifier).softRefresh();
      }

      final currentUserId = container.read(authProvider)?.id;
      if (currentUserId != null) {
        GlobalChatNotificationService.init(currentUserId, container, force: true);
      }
    }
  });

  container.read(authProvider.notifier).restoreSession(); // Removed await to prevent app startup lag

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const TallyCareApp(),
    ),
  );
}

final rootNavigatorKey = GlobalKey<NavigatorState>();

String _getHomeRouteForAgent(Agent? agent) {
  if (agent == null) return '/login';
  if (agent.isMarketingAI) return '/sales-channel?tab=2';
  if (!kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS)) {
    return '/mobile-home';
  }
  if (agent.isAdmin) return '/admin';
  if (agent.isAccountant) return '/accountant';
  if (agent.isSales) return '/sales';
  if (agent.isSupport || agent.isHR || agent.isProjectCoordinator) return '/support';
  return '/dashboard';
}

final routerProvider = Provider<GoRouter>((ref) {
  final authNotifier = ValueNotifier<Agent?>(ref.read(authProvider));
  ref.listen<Agent?>(authProvider, (prev, next) {
    if (prev?.id != next?.id || prev?.role != next?.role) {
      authNotifier.value = next;
    }
  });
  ref.onDispose(authNotifier.dispose);

  final initialAuth = ref.read(authProvider);

  return GoRouter(
    navigatorKey: rootNavigatorKey,
    refreshListenable: authNotifier,
    debugLogDiagnostics: false,
    initialLocation: initialAuth == null ? '/login' : '/',
    redirect: (context, state) {
      final authState = ref.read(authProvider);
      final isLoggedIn = authState != null;
      final isAdmin = authState?.isAdmin ?? false;
      final isSupportHead = authState?.isSupportHead ?? false;
      final isAccountant = authState?.isAccountant ?? false;
      final isSupport = authState?.isSupport ?? false;
      final isHR = authState?.isHR ?? false;
      final isProjectCoordinator = authState?.isProjectCoordinator ?? false;
      final isSoftwareDeveloper = authState?.isSoftwareDeveloper ?? false;

      // Read settings dynamically to avoid destroying GoRouter instance on load
      final appSettingsAsync = ref.read(appSettingsProvider);
      final appSettings = appSettingsAsync.maybeWhen(
        data: (value) => value,
        orElse: () => null,
      );
      final advancedSettingsAsync = ref.read(advancedSettingsProvider);
      final advancedSettings = advancedSettingsAsync.maybeWhen(
        data: (value) => value,
        orElse: () => null,
      );
      final isLoggingIn = state.uri.toString() == '/login';
      final isResettingPassword = state.matchedLocation.startsWith(
        '/reset-password',
      );
      final isAdminSignup = state.matchedLocation.startsWith('/admin-signup');
      
      // Redirect to login if not authenticated
      if (!isLoggedIn &&
          !isLoggingIn &&
          !isResettingPassword &&
          !isAdminSignup) {
        return '/login';
      }

      // If logged in and hitting /login or root /, send directly to role-specific home
      if (isLoggedIn && (isLoggingIn || state.matchedLocation == '/')) {
        return _getHomeRouteForAgent(authState);
      }

      if (authState?.isMarketingAI == true) {
        if (!state.matchedLocation.startsWith('/sales-channel') && !state.matchedLocation.startsWith('/mobile-app-sales') && !state.matchedLocation.startsWith('/profile')) {
          return _getHomeRouteForAgent(authState);
        }
      }

      // Role-based access control (Root handled by RootRedirectionWidget)

      final location = state.matchedLocation;
      String? featureKey;
      if (location.startsWith('/reports')) {
        featureKey = 'enable_reports';
      } else if (location.startsWith('/deals')) {
        featureKey = 'enable_deals';
      } else if (location.startsWith('/notifications')) {
        featureKey = 'enable_notifications';
      }

      if (featureKey != null && appSettings != null) {
        final enabled = appSettings[featureKey] ?? true;
        if (!enabled) {
          if (!isLoggedIn) return '/login';
          return _getHomeRouteForAgent(authState);
        }
      }

      // Per-role screen visibility using advanced settings (role_permissions)
      if (advancedSettings != null && isLoggedIn) {
        String? screenId;
        if (location.startsWith('/reports')) {
          screenId = 'reports';
        } else if (location.startsWith('/deals')) {
          screenId = 'deals';
        } else if (location.startsWith('/settings')) {
          screenId = 'settings';
        }

        if (screenId != null) {
          final roleName = authState.role;
          final canSee = advancedSettings.canRoleSeeScreen(
            roleName,
            screenId,
          );
          if (!canSee) {
            return _getHomeRouteForAgent(authState);
          }
        }
      }

      if (!isAdmin && !isAccountant && location.startsWith('/revenue')) {
        if (!isLoggedIn) return '/login';
        return _getHomeRouteForAgent(authState);
      }

      // Prevent unauthorized access (basic)
      // Note: A more robust RBAC would check every route against the role
      if (!isAdmin &&
          (state.matchedLocation == '/admin' ||
              state.matchedLocation.startsWith('/admin/'))) {
        return _getHomeRouteForAgent(authState);
      }
      if (!isAccountant && state.matchedLocation.startsWith('/accountant')) {
        return _getHomeRouteForAgent(authState);
      }
      if (!isSupport && !isHR && !isProjectCoordinator && !isAccountant && !isAdmin && state.matchedLocation.startsWith('/support')) {
        return _getHomeRouteForAgent(authState);
      }
      if (!isAdmin && state.matchedLocation.startsWith('/settings')) {
        return _getHomeRouteForAgent(authState);
      }
      if (!isAdmin &&
          !isAccountant &&
          !isSupport &&
          !isHR &&
          !isProjectCoordinator &&
          !isSupportHead &&
          state.matchedLocation.startsWith('/reports')) {
        return _getHomeRouteForAgent(authState);
      }

      // Sales channel access: only specific agent IDs are allowed
      if (state.matchedLocation.startsWith('/sales-channel')) {
        const allowedSalesChannelIds = {
          '14db36db-0cb9-44ef-8032-d9610b3bc797',
          'b77b3738-4dfc-4515-a1fd-d6fb170423f4',
          'd8aa6435-9e02-4bab-9acc-ae1f5f3d6a1c',
          '5a06a8df-97f1-4dbf-bc13-9724a3c779c1',
          'd9572a84-762b-4c8b-8ef5-7da0345e3ea8',
          '0a5aeeb8-9544-4dc8-920f-e26c192b0dd3',
          'f3b54de6-0372-4648-ad87-3e98089efc2d',
        };
        final userId = authState?.id ?? '';
        final isMarketingAI = authState?.isMarketingAI ?? false;
        if (!allowedSalesChannelIds.contains(userId) && !isMarketingAI) {
          if (!isLoggedIn) return '/login';
          return _getHomeRouteForAgent(authState);
        }
      }

      if (state.matchedLocation.startsWith('/mobile-app-sales')) {
        final isMarketingAI = authState?.isMarketingAI ?? false;
        final fullName = authState?.fullName.toLowerCase() ?? '';
        final username = authState?.username.toLowerCase() ?? '';
        final isAllowed = isMarketingAI || 
           fullName.contains('parvathy') || username.contains('parvathy') ||
           fullName.contains('parvathi') || username.contains('parvathi') ||
           fullName.contains('anjali') || username.contains('anjali') ||
           fullName.contains('sidharth') || username.contains('sidharth') ||
           fullName.contains('rinsiya') || username.contains('rinsiya') ||
           fullName.contains('athira') || username.contains('athira') ||
           fullName.contains('vismaya') || username.contains('vismaya');
        
        if (!isAllowed) {
          if (!isLoggedIn) return '/login';
          return _getHomeRouteForAgent(authState);
        }
      }

      // Deals tracker access: all employees except admin & software developer role agents
      if (state.matchedLocation.startsWith('/deals-tracker')) {
        if (!isLoggedIn) return '/login';
        if (isAdmin || isSoftwareDeveloper) {
          return _getHomeRouteForAgent(authState);
        }
      }

      // Private Leads access: only Sidharth & Admins are allowed
      if (state.matchedLocation.startsWith('/private-leads')) {
        const allowedPrivateLeadsIds = {
          'd8aa6435-9e02-4bab-9acc-ae1f5f3d6a1c', // Sidharth
        };
        final userId = authState?.id ?? '';
        final isSidharth = allowedPrivateLeadsIds.contains(userId) ||
            (authState?.fullName.toLowerCase().contains('sidharth') ?? false) ||
            isAdmin;
        if (!isSidharth) {
          if (!isLoggedIn) return '/login';
          return _getHomeRouteForAgent(authState);
        }
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/',
        builder: (context, state) => const RootRedirectionWidget(),
      ),
      GoRoute(
        path: '/dashboard',
        builder: (context, state) => const AgentDashboardPage(),
      ),
      GoRoute(
        path: '/admin',
        builder: (context, state) => const AdminDashboardPage(),
      ),
      GoRoute(
        path: '/accountant',
        builder: (context, state) => const BillsPage(),
      ),
      GoRoute(
        path: '/support',
        builder: (context, state) => const SupportDashboardPage(),
      ),
      GoRoute(
        path: '/sales',
        builder: (context, state) => const SalesDashboardPage(),
      ),
      GoRoute(
        path: '/private-leads',
        builder: (context, state) => const PrivateLeadsPage(),
      ),
      GoRoute(
        path: '/developer-crm',
        builder: (context, state) => DeveloperCrmEntryApp(
          onExit: () {
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/chat');
            }
          },
        ),
      ),
      GoRoute(path: '/dev-crm/dashboard', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/clients', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/deliverables', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/tasks', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/pending', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/billing', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/team', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/settings', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/activity', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/unauthorized', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/change-password', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/clients/:id', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/work-items/:id/edit', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/dev-crm/tasks/:id', builder: (context, state) => DeveloperCrmEntryApp(onExit: () => context.canPop() ? context.pop() : context.go('/chat'))),
      GoRoute(path: '/tasks/:id', redirect: (context, state) => '/dev-crm/tasks/${state.pathParameters['id']}'),
      GoRoute(path: '/clients/:id', redirect: (context, state) => '/dev-crm/clients/${state.pathParameters['id']}'),

      GoRoute(
        path: '/tickets',
        builder: (context, state) {
          final view = state.uri.queryParameters['view'];
          return TicketsPage(initialView: view);
        },
      ),
      GoRoute(
        path: '/past-tickets',
        builder: (context, state) => const PastTicketsPage(),
      ),
      GoRoute(
        path: '/alerts',
        builder: (context, state) => const TicketAlertsPage(),
      ),
      GoRoute(
        path: '/calls',
        builder: (context, state) => const CallHistoryPage(),
      ),
      GoRoute(
        path: '/customer-channel',
        builder: (context, state) => const CustomerChannelPage(),
      ),
      GoRoute(path: '/bills', builder: (context, state) => const BillsPage()),
      GoRoute(
        path: '/customers',
        builder: (context, state) {
          final filter = state.uri.queryParameters['filter'];
          final initialFilter = filter == 'expired' ? 'Expired' : 'All';
          return CustomersPage(initialFilter: initialFilter);
        },
      ),
      GoRoute(
        path: '/amc-reminder',
        builder: (context, state) => const AmcReminderPage(),
      ),
      GoRoute(
        path: '/customers/add',
        builder: (context, state) => const AddCustomerPage(),
      ),
      GoRoute(
        path: '/customer/:id',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return CustomerDetailPage(customerId: id);
        },
      ),
      GoRoute(
        path: '/customer/:id/history',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return CustomerHistoryPage(customerId: id);
        },
      ),
      GoRoute(
        path: '/customer/:id/edit',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return EditCustomerPage(customerId: id);
        },
      ),
      GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
      GoRoute(
        path: '/ticket/:id',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return TicketDetailPage(ticketId: id);
        },
      ),
      GoRoute(
        path: '/profile',
        builder: (context, state) => const ProfilePage(),
      ),
      GoRoute(path: '/users', builder: (context, state) => const UsersPage()),
      GoRoute(
        path: '/users/add',
        builder: (context, state) => const AddUserPage(),
      ),
      GoRoute(
        path: '/reset-password',
        builder: (context, state) => const ResetPasswordVerifyPage(),
      ),
      GoRoute(
        path: '/reset-password/new/:agentId',
        builder: (context, state) {
          final agentId = state.pathParameters['agentId']!;
          final extra = state.extra;
          String username = '';
          if (extra is Map) {
            final u = extra['username'];
            if (u is String) username = u;
          }
          return ResetPasswordNewPage(agentId: agentId, username: username);
        },
      ),
      GoRoute(
        path: '/admin-signup',
        builder: (context, state) => const AdminSignupEmailVerifyPage(),
      ),
      GoRoute(
        path: '/admin-signup/details',
        builder: (context, state) {
          final extra = state.extra;
          String email = '';
          if (extra is Map) {
            final e = extra['email'];
            if (e is String) email = e;
          }
          return AdminSignupDetailsPage(email: email);
        },
      ),
      GoRoute(
        path: '/reports',
        builder: (context, state) => const ReportsPage(),
      ),
      GoRoute(
        path: '/revenue',
        builder: (context, state) => const RevenuePage(),
      ),
      GoRoute(
        path: '/settings',
        builder: (context, state) => const AppSettingsPage(),
      ),
      GoRoute(
        path: '/notifications',
        builder: (context, state) => const NotificationsPage(),
      ),
      GoRoute(
        path: '/sales-opportunity',
        builder: (context, state) => const SalesOpportunityPage(),
      ),
      GoRoute(path: '/deals', builder: (context, state) => const DealsPage()),
      GoRoute(path: '/leaves', builder: (context, state) => const LeavesPage()),
      GoRoute(
        path: '/proposal-generator',
        builder: (context, state) => const ProposalGeneratorPage(),
      ),
      GoRoute(
        path: '/leads',
        builder: (context, state) => const LeadsPage(),
      ),
      GoRoute(
        path: '/deals-tracker',
        builder: (context, state) => const DealsTrackerPage(),
      ),
      GoRoute(
        path: '/mobile-home',
        builder: (context, state) => const MobileHomePage(),
      ),
      GoRoute(
        path: '/chat',
        builder: (context, state) => const GlobalChatPage(),
      ),
      GoRoute(
        path: '/sales-channel',
        builder: (context, state) => const SalesChatPage(),
      ),
      GoRoute(
        path: '/mobile-app-sales',
        builder: (context, state) => const MobileAppSalesPage(),
      ),
      GoRoute(
        path: '/channel/all-aroundtally',
        builder: (context, state) => const AllAroundTallyChatPage(),
      ),
      GoRoute(
        path: '/chat/dm/:userId',
        builder: (context, state) {
          final userId = state.pathParameters['userId']!;
          return DirectMessagePage(partnerId: userId);
        },
      ),
      GoRoute(
        path: '/c/:channelId',
        builder: (context, state) {
          final channelId = state.pathParameters['channelId']!;
          return CustomChannelChatPage(channelId: channelId);
        },
      ),
    ],
  );
});

class TallyCareApp extends ConsumerWidget {
  const TallyCareApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final appThemeType = ref.watch(themeProvider);
    final themeMode = appThemeType == AppThemeType.white ? ThemeMode.light : ThemeMode.dark;

    return MaterialApp.router(
      title: 'TallyCare',
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      themeMode: themeMode,
      routerConfig: router,
      debugShowCheckedModeBanner: false,
      builder: (context, child) {
        final isDark = themeMode == ThemeMode.dark;
        final isPink = appThemeType == AppThemeType.pink;
        
        return Container(
          decoration: BoxDecoration(
            color: isPink ? AppColors.pinkThemeMain : null,
            gradient: isDark && !isPink
                ? const LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Color(0xFF0F172A),
                      Color(0xFF1E3A8A),
                      Color(0xFF020617),
                    ],
                  )
                : null,
          ),
          child: AppUpdateGate(child: child ?? const SizedBox()),
        );
      },
    );
  }
}


class RootRedirectionWidget extends ConsumerWidget {
  const RootRedirectionWidget({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isMobile = MediaQuery.of(context).size.width <= 900;
    
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      if (isMobile) {
        context.go('/mobile-home');
      } else {
        final authState = ref.read(authProvider);
        context.go(_getHomeRouteForAgent(authState));
      }
    });

    return const Scaffold(
      backgroundColor: Color(0xFF1A1D21),
      body: Center(child: CircularProgressIndicator()),
    );
  }
}
