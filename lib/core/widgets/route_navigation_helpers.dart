import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'app_dialogs.dart';

/// Memetakan tipe manuver OSRM menjadi ikon petunjuk arah Google Maps
IconData maneuverIconData(String maneuverType) {
  switch (maneuverType) {
    case 'arrive':
      return Icons.flag_rounded;
    case 'left':
    case 'sharp_left':
      return Icons.turn_left_rounded;
    case 'slight_left':
      return Icons.turn_slight_left_rounded;
    case 'right':
    case 'sharp_right':
      return Icons.turn_right_rounded;
    case 'slight_right':
      return Icons.turn_slight_right_rounded;
    case 'uturn':
      return Icons.u_turn_left_rounded;
    case 'roundabout':
      return Icons.roundabout_right_rounded;
    case 'straight':
    default:
      return Icons.straight_rounded;
  }
}

/// Format jarak meter ke tampilan Google Maps ("250 m" / "1.4 km")
String formatDistanceMeters(int meters) {
  if (meters < 1000) {
    return '${meters < 10 ? 10 : meters} m';
  }
  return '${(meters / 1000).toStringAsFixed(1)} km';
}

/// Membuka navigasi turn-by-turn Google Maps eksternal (mendukung Web & Mobile)
Future<void> launchGoogleMapsDirections(
  BuildContext context, {
  double? destLat,
  double? destLng,
  double? originLat,
  double? originLng,
  required String fallbackAddress,
}) async {
  if (destLat != null && destLng != null) {
    final originParam = (originLat != null && originLng != null)
        ? '&origin=$originLat,$originLng'
        : '';
    final Uri webDirUri = Uri.parse(
      'https://www.google.com/maps/dir/?api=1$originParam&destination=$destLat,$destLng&travelmode=two-wheeler',
    );
    final Uri navUri = Uri.parse('google.navigation:q=$destLat,$destLng&mode=l');
    final Uri geoUri = Uri.parse('geo:$destLat,$destLng?q=$destLat,$destLng');

    try {
      if (kIsWeb) {
        final bool launched = await launchUrl(
          webDirUri,
          mode: LaunchMode.platformDefault,
        );
        if (launched) return;
      } else {
        if (await canLaunchUrl(navUri)) {
          final bool launched = await launchUrl(
            navUri,
            mode: LaunchMode.externalApplication,
          );
          if (launched) return;
        }
        if (await canLaunchUrl(geoUri)) {
          final bool launched = await launchUrl(
            geoUri,
            mode: LaunchMode.externalApplication,
          );
          if (launched) return;
        }
        final bool launched = await launchUrl(
          webDirUri,
          mode: LaunchMode.externalApplication,
        );
        if (launched) return;
      }
    } catch (_) {}
  } else {
    final String clean = Uri.encodeComponent('$fallbackAddress, Lhokseumawe');
    final Uri webUri =
        Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$clean');
    try {
      final bool launched = await launchUrl(
        webUri,
        mode: kIsWeb
            ? LaunchMode.platformDefault
            : LaunchMode.externalApplication,
      );
      if (launched) return;
    } catch (_) {}
  }

  await Clipboard.setData(ClipboardData(text: fallbackAddress));
  if (context.mounted) {
    AppToast.showSuccess(
      context,
      'Koordinat/alamat tujuan disalin ke papan klip: $fallbackAddress',
    );
  }
}

