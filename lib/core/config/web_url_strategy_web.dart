import 'package:flutter_web_plugins/url_strategy.dart';

/// Mengaktifkan PathUrlStrategy pada Flutter Web agar URL browser bersih
/// serta tombol Back dan Refresh (F5) browser bekerja presisi pada setiap rute.
void configureWebUrlStrategy() {
  usePathUrlStrategy();
}

