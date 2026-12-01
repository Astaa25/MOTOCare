import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../theme/app_colors.dart';
import 'app_bottom_nav.dart';

/// Shell Navigasi Terpusat MotoCare (N-02)
/// Membungkus tab utama dengan Floating Bottom Nav tunggal serta
/// memastikan tombol Back Android pada tab sekunder kembali ke /home terlebih dahulu.
class MainNavigationShell extends StatelessWidget {
  final Widget child;
  final String currentLocation;

  const MainNavigationShell({
    super.key,
    required this.child,
    required this.currentLocation,
  });

  @override
  Widget build(BuildContext context) {
    final bool isRootTab = currentLocation == '/home';

    return PopScope(
      canPop: isRootTab,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !isRootTab) {
          context.go('/home');
        }
      },
      child: Scaffold(
        backgroundColor: AppColors.background,
        body: child,
        bottomNavigationBar: AppBottomNav(
          currentLocation: currentLocation,
        ),
      ),
    );
  }
}
