import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'auth_grace.dart';
import 'screens/dashboard.dart';
import 'screens/onboarding.dart';
import 'screens/settings.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  runApp(const AegisApp());
}

class AegisApp extends StatefulWidget {
  const AegisApp({super.key});
  @override
  State<AegisApp> createState() => _AegisAppState();
}

class _AegisAppState extends State<AegisApp> {
  bool _loading        = true;
  bool _showOnboarding = false;

  @override
  void initState() {
    super.initState();
    _checkOnboarding();
  }

  Future<void> _checkOnboarding() async {
    final prefs = await SharedPreferences.getInstance();
    final done  = prefs.getBool('onboarding_done') ?? false;
    setState(() {
      _showOnboarding = !done;
      _loading        = false;
    });
  }

  void _onOnboardingDone() {
    setState(() => _showOnboarding = false);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F1117),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF4067D0),
          surface: Color(0xFF161920),
        ),
      ),
      home: _loading
          ? const Scaffold(backgroundColor: Color(0xFF0F1117))
          : _showOnboarding
              ? OnboardingScreen(onFinish: _onOnboardingDone)
              : const AppLockWrapper(),
    );
  }
}

// ── App lock ───────────────────────────────────────────────────────────────

class AppLockWrapper extends StatefulWidget {
  const AppLockWrapper({super.key});
  @override
  State<AppLockWrapper> createState() => _AppLockWrapperState();
}

class _AppLockWrapperState extends State<AppLockWrapper>
    with WidgetsBindingObserver {
  bool _isAuthenticated = false;
  bool _isAuthenticating = false;
  final LocalAuthentication auth = LocalAuthentication();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.delayed(Duration.zero, () => _authenticate());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      if (_isAuthenticating) auth.stopAuthentication();
      // Only lock if outside grace period
      if (!AuthGrace.withinGrace) {
        setState(() {
          _isAuthenticated  = false;
          _isAuthenticating = false;
        });
      }
    } else if (state == AppLifecycleState.resumed) {
      if (!_isAuthenticated && !_isAuthenticating) {
        if (AuthGrace.withinGrace) {
          setState(() => _isAuthenticated = true);
        } else {
          _authenticate();
        }
      }
    }
  }

  Future<void> _authenticate() async {
    if (_isAuthenticating) return;
    setState(() => _isAuthenticating = true);
    bool authenticated = false;
    try {
      authenticated = await auth.authenticate(
        localizedReason: 'Accès sécurisé Aegis',
        biometricOnly: true,
      );
    } catch (e) {
      debugPrint("Auth Error: $e");
    }
    if (mounted) {
      if (authenticated) AuthGrace.record();
      setState(() {
        _isAuthenticating = false;
        _isAuthenticated  = authenticated;
      });
      if (!authenticated) {
        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted) _authenticate();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_isAuthenticated) {
      return Scaffold(
        backgroundColor: const Color(0xFF0F1117),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 48),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Container(
                  width: 72, height: 72,
                  decoration: BoxDecoration(
                    color: const Color(0xFF4067D0).withOpacity(0.07),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                        color: const Color(0xFF4067D0).withOpacity(0.18)),
                  ),
                  child: const Icon(Icons.shield_outlined,
                      size: 32, color: Color(0xFF4067D0)),
                ),
                const SizedBox(height: 24),
                const Text(
                  "Aegis Lock",
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "Empreinte ou Face ID requis",
                  style: TextStyle(
                      color: Colors.white.withOpacity(0.3), fontSize: 13),
                ),
                const SizedBox(height: 56),
                GestureDetector(
                  onTap: _authenticate,
                  child: Container(
                    width: 64, height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF4067D0).withOpacity(0.08),
                      border: Border.all(
                          color: const Color(0xFF4067D0).withOpacity(0.22)),
                    ),
                    child: const Icon(Icons.fingerprint,
                        color: Color(0xFF4067D0), size: 30),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  _isAuthenticating
                      ? "Vérification…"
                      : "Appuyer pour déverrouiller",
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.22),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return const MainNavigator();
  }
}

// ── Main navigation ────────────────────────────────────────────────────────

class MainNavigator extends StatefulWidget {
  const MainNavigator({super.key});
  @override
  State<MainNavigator> createState() => _MainNavigatorState();
}

class _MainNavigatorState extends State<MainNavigator> {
  int _currentIndex = 0;
  VoidCallback? _refreshDashboard;
  late final PageController _pageController = PageController();

  static const Color _accent = Color(0xFF4067D0);
  static const Color _card   = Color(0xFF161920);
  static const Color _border = Color(0xFF232840);

  static const List<_NavItem> _navItems = [
    _NavItem(icon: Icons.shield_outlined, activeIcon: Icons.shield, label: "Aegis"),
    _NavItem(icon: Icons.tune,            activeIcon: Icons.tune,   label: "Config"),
  ];

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _onTabTap(int i) async {
    if (i == _currentIndex) return;
    if (i == 0 && _currentIndex != 0) _refreshDashboard?.call();
    setState(() => _currentIndex = i);
    _pageController.animateToPage(
      i,
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeInOut,
    );
  }

  void _onPageChanged(int i) {
    if (i == 0 && _currentIndex != 0) _refreshDashboard?.call();
    setState(() => _currentIndex = i);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      backgroundColor: const Color(0xFF0F1117),
      body: PageView(
        controller: _pageController,
        onPageChanged: _onPageChanged,
        children: [
          DashboardPage(onRegisterRefresh: (fn) => _refreshDashboard = fn),
          const SettingsPage(),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Container(
            height: 62,
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.3),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: List.generate(_navItems.length, (i) {
                final item   = _navItems[i];
                final active = _currentIndex == i;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _onTabTap(i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                      decoration: active
                          ? BoxDecoration(
                              color: _accent.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(11),
                            )
                          : null,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            active ? item.activeIcon : item.icon,
                            color: active
                                ? _accent
                                : Colors.white.withOpacity(0.28),
                            size: 19,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item.label,
                            style: TextStyle(
                              color: active
                                  ? _accent
                                  : Colors.white.withOpacity(0.28),
                              fontSize: 10,
                              fontWeight: active
                                  ? FontWeight.w600
                                  : FontWeight.normal,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
            ),
          ),
        ),
      ),
    );
  }
}

class _NavItem {
  const _NavItem(
      {required this.icon, required this.activeIcon, required this.label});
  final IconData icon;
  final IconData activeIcon;
  final String label;
}
