import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'screens/dashboard.dart';
import 'screens/devices.dart';
import 'screens/settings.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AegisApp());
}

class AegisApp extends StatelessWidget {
  const AegisApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F1115),
      ),
      home: const AppLockWrapper(),
    );
  }
}

class AppLockWrapper extends StatefulWidget {
  const AppLockWrapper({super.key});
  @override
  State<AppLockWrapper> createState() => _AppLockWrapperState();
}

class _AppLockWrapperState extends State<AppLockWrapper> with WidgetsBindingObserver {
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
      // Cancel any ongoing biometric prompt — leaving it open when the screen
      // turns off can block the OS lock and interfere with the background service.
      if (_isAuthenticating) auth.stopAuthentication();
      setState(() {
        _isAuthenticated  = false;
        _isAuthenticating = false;
      });
    } else if (state == AppLifecycleState.resumed) {
      if (!_isAuthenticated && !_isAuthenticating) _authenticate();
    }
  }

  Future<void> _authenticate() async {
    if (_isAuthenticating) return;
    setState(() => _isAuthenticating = true);
    bool authenticated = false;
    try {
      authenticated = await auth.authenticate(
        localizedReason: 'Accès sécurisé Aegis',
      );
    } catch (e) {
      debugPrint("Auth Error: $e");
    }
    if (mounted) {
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
        backgroundColor: const Color(0xFF0F1115),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.security, size: 100, color: Color(0xFF64FFDA)),
              const SizedBox(height: 40),
              const Text("AEGIS SYSTEM LOCKED", style: TextStyle(color: Colors.white, letterSpacing: 4, fontWeight: FontWeight.bold)),
              const SizedBox(height: 50),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF64FFDA), foregroundColor: Colors.black),
                onPressed: _authenticate,
                child: const Text("UNLOCK"),
              )
            ],
          ),
        ),
      );
    }
    return const MainNavigator();
  }
}

class MainNavigator extends StatefulWidget {
  const MainNavigator({super.key});
  @override
  State<MainNavigator> createState() => _MainNavigatorState();
}

class _MainNavigatorState extends State<MainNavigator> {
  int _currentIndex = 0;
  final List<Widget> _pages = [const DashboardPage(), const DevicesPage(), const SettingsPage()];

  static const Color _cyan   = Color(0xFF64FFDA);
  static const Color _card   = Color(0xFF161920);
  static const Color _border = Color(0xFF1E2530);

  static const List<_NavItem> _navItems = [
    _NavItem(icon: Icons.shield_outlined,     activeIcon: Icons.shield,       label: "AEGIS"),
    _NavItem(icon: Icons.track_changes,       activeIcon: Icons.track_changes, label: "SONAR"),
    _NavItem(icon: Icons.tune,                activeIcon: Icons.tune,          label: "CONFIG"),
  ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      backgroundColor: const Color(0xFF0F1115),
      body: IndexedStack(index: _currentIndex, children: _pages),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Container(
            height: 68,
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: _border),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.5),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              children: List.generate(_navItems.length, (i) {
                final item = _navItems[i];
                final active = _currentIndex == i;
                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _currentIndex = i),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
                      decoration: active
                          ? BoxDecoration(
                              color: _cyan.withOpacity(0.1),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: _cyan.withOpacity(0.25)),
                            )
                          : null,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            active ? item.activeIcon : item.icon,
                            color: active ? _cyan : Colors.white.withOpacity(0.3),
                            size: 22,
                          ),
                          const SizedBox(height: 3),
                          Text(
                            item.label,
                            style: TextStyle(
                              color: active ? _cyan : Colors.white.withOpacity(0.25),
                              fontFamily: 'monospace',
                              fontSize: 9,
                              fontWeight: active ? FontWeight.bold : FontWeight.normal,
                              letterSpacing: 1.5,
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
  const _NavItem({required this.icon, required this.activeIcon, required this.label});
  final IconData icon;
  final IconData activeIcon;
  final String label;
}