import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Memeriksa secara aman apakah rute saat ini memiliki riwayat kembali,
/// kompatibel baik saat memakai GoRouter maupun MaterialApp dalam pengujian unit/widget.
bool canNavigateBack(BuildContext context) {
  final router = GoRouter.maybeOf(context);
  if (router != null) {
    return router.canPop();
  }
  return Navigator.of(context).canPop();
}

/// Navigasi kembali aman yang mempertahankan stack riwayat bila ada,
/// dan fallback ke rute parent yang sesuai bila pengguna masuk langsung (mis. setelah refresh F5).
void safeNavigateBack(
  BuildContext context, {
  String fallbackRoute = '/home',
}) {
  final router = GoRouter.maybeOf(context);
  if (router != null && router.canPop()) {
    router.pop();
    return;
  }

  final nav = Navigator.of(context);
  if (nav.canPop()) {
    nav.pop();
    return;
  }

  if (router != null) {
    router.go(fallbackRoute);
  }
}

/// Tombol Kembali standar MotoCare untuk AppBar seluruh layar turunan
class AppBarBackButton extends StatelessWidget {
  const AppBarBackButton({
    super.key,
    this.fallbackRoute = '/home',
    this.color,
    this.onPressed,
  });

  final String fallbackRoute;
  final Color? color;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      icon: Icon(Icons.arrow_back_rounded, color: color),
      tooltip: 'Kembali',
      onPressed: onPressed ??
          () => safeNavigateBack(context, fallbackRoute: fallbackRoute),
    );
  }
}
