import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'background_lock_service.dart';
import 'permissions.dart';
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
        scaffoldBackgroundColor: const Color(0xFF0B0D14),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF4F7EFF),
          surface: Color(0xFF111520),
        ),
      ),
      home: _loading
          ? const Scaffold(backgroundColor: Color(0xFF0B0D14))
          : _showOnboarding
              ? OnboardingScreen(onFinish: _onOnboardingDone)
              : const MainNavigator(),
    );
  }
}

// ── Main navigation ────────────────────────────────────────────────────────

class MainNavigator extends StatefulWidget {
  const MainNavigator({super.key});
  @override
  State<MainNavigator> createState() => _MainNavigatorState();
}

class _MainNavigatorState extends State<MainNavigator>
    with SingleTickerProviderStateMixin {
  int _currentIndex = 0;
  VoidCallback? _refreshDashboard;
  late final PageController _pageController = PageController();
  bool _showTabHint = false;

  late final AnimationController _pulseCtrl;
  late final Animation<double>   _pulseAnim;

  static const Color _accent = Color(0xFF4F7EFF);
  static const Color _bg     = Color(0xFF0B0D14);
  static const Color _card   = Color(0xFF111520);
  static const Color _border = Color(0xFF1C2035);

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    )..repeat(reverse: true);
    _pulseAnim = CurvedAnimation(parent: _pulseCtrl, curve: Curves.easeInOut);
    _autoRestartService();
    _loadHintState();
  }

  Future<void> _loadHintState() async {
    final prefs    = await SharedPreferences.getInstance();
    final paired   = prefs.getString('pairing_identifier') != null;
    final hintDone = prefs.getBool('tab_hint_done') ?? false;
    if (mounted) setState(() => _showTabHint = !hintDone && !paired);
  }

  Future<void> _autoRestartService() async {
    // Request BLE (scan/advertise/connect) + notification permissions before any
    // advertise happens — without BLUETOOTH_ADVERTISE the radio call crashes the app.
    // Idempotent: already-granted permissions return instantly with no prompt.
    await AegisPermissions.ensure();

    final prefs = await SharedPreferences.getInstance();
    if (!(prefs.getBool('auto_lock_enabled') ?? false)) return;
    final addr = prefs.getString('target_device_id');
    final id   = prefs.getString('pairing_identifier');
    if (addr == null || id == null) return;
    final rawThreshold = prefs.get('auto_lock_threshold');
    final threshold    = rawThreshold != null ? (rawThreshold as num).toInt() : -65;
    final rawDelay     = prefs.get('auto_lock_delay');
    final delay        = rawDelay != null ? (rawDelay as num).toInt() : 10;
    final autoUnlock   = prefs.getBool('auto_unlock_enabled') ?? false;
    try {
      await BackgroundLockService.start(
        targetAddress: addr,
        identifier:    id,
        threshold:     threshold,
        delay:         delay,
        autoUnlock:    autoUnlock,
      );
    } catch (_) {}
  }

  static const List<_NavItem> _navItems = [
    _NavItem(icon: Icons.shield_outlined, activeIcon: Icons.shield, label: "Aegis"),
    _NavItem(icon: Icons.tune,            activeIcon: Icons.tune,   label: "Config"),
  ];

  @override
  void dispose() {
    _pulseCtrl.dispose();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _onTabTap(int i) async {
    if (i == _currentIndex) return;
    if (i == 1 && _showTabHint) {
      // Première visite sur Config → efface la flèche de l'onglet définitivement
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('tab_hint_done', true);
      if (mounted) setState(() => _showTabHint = false);
    }
    if (i == 0 && _currentIndex != 0) {
      _refreshDashboard?.call();
      _loadHintState();
    }
    setState(() => _currentIndex = i);
    _pageController.animateToPage(
      i,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeInOut,
    );
  }

  void _onPageChanged(int i) {
    if (i == 0 && _currentIndex != 0) {
      _refreshDashboard?.call();
      _loadHintState();
    }
    setState(() => _currentIndex = i);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBody: true,
      backgroundColor: _bg,
      body: PageView(
        controller: _pageController,
        onPageChanged: _onPageChanged,
        children: [
          DashboardPage(
            onRegisterRefresh: (fn) => _refreshDashboard = fn,
            onNavigateToSettings: () => _onTabTap(1),
          ),
          const SettingsPage(),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Container(
            height: 58,
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: _border),
            ),
            child: Row(
              children: List.generate(_navItems.length, (i) {
                final item      = _navItems[i];
                final active    = _currentIndex == i;
                final isHintTab = _showTabHint && i == 1;

                final tabColumn = Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      active ? item.activeIcon : item.icon,
                      color: active
                          ? _accent
                          : Colors.white.withOpacity(0.25),
                      size: 18,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      item.label,
                      style: TextStyle(
                        color: active
                            ? _accent
                            : Colors.white.withOpacity(0.25),
                        fontSize: 10,
                        fontWeight: active
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                );

                return Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _onTabTap(i),
                    child: isHintTab
                        ? AnimatedBuilder(
                            animation: _pulseAnim,
                            builder: (_, __) => Transform.scale(
                              scale: 1.0 + _pulseAnim.value * 0.12,
                              child: Container(
                                margin: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 7),
                                decoration: BoxDecoration(
                                  color: _accent.withOpacity(
                                      0.06 + _pulseAnim.value * 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: _accent.withOpacity(
                                        0.25 + _pulseAnim.value * 0.55),
                                    width: 1.5,
                                  ),
                                ),
                                child: tabColumn,
                              ),
                            ),
                          )
                        : AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            margin: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 7),
                            decoration: active
                                ? BoxDecoration(
                                    color: _accent.withOpacity(0.1),
                                    borderRadius: BorderRadius.circular(10),
                                  )
                                : null,
                            child: tabColumn,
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
