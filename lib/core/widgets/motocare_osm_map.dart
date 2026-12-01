import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import '../theme/app_colors.dart';

/// TileProvider ringan transparan khusus lingkungan widget test agar tidak memicu HTTP error.
class _TestSafeTileProvider extends TileProvider {
  // 1x1 transparent PNG bytes
  static final Uint8List _transparentPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
  );

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) {
    return MemoryImage(_transparentPng);
  }
}

bool get _isWidgetTestEnv =>
    WidgetsBinding.instance.toString().contains('TestWidgetsFlutterBinding');

/// Peta OpenStreetMap Real-Time ala Google Maps/Gojek/Grab (Web, Android, iOS, Desktop).
class MotocareLiveOsmMap extends StatefulWidget {
  const MotocareLiveOsmMap({
    super.key,
    required this.userLat,
    required this.userLng,
    required this.mechLat,
    required this.mechLng,
    required this.heading,
    required this.isArrived,
    required this.mechanicName,
    this.routeWaypoints = const <List<double>>[],
    this.fullRouteWaypoints = const <List<double>>[],
    this.mapController,
    this.followMechanic = true,
    this.showRecenterButton = true,
    this.showPickupLabel = true,
    this.destinationLabel = 'Titik Jemput',
    this.driverLabel,
    this.isMechanicView = false,
  });

  final double userLat;
  final double userLng;
  final double mechLat;
  final double mechLng;
  final double heading;
  final bool isArrived;
  final String mechanicName;
  final List<List<double>> routeWaypoints;
  final List<List<double>> fullRouteWaypoints;
  final MapController? mapController;
  final bool followMechanic;
  final bool showRecenterButton;
  final bool showPickupLabel;
  final String destinationLabel;
  final String? driverLabel;
  final bool isMechanicView;

  @override
  State<MotocareLiveOsmMap> createState() => _MotocareLiveOsmMapState();
}

class _MotocareLiveOsmMapState extends State<MotocareLiveOsmMap>
    with SingleTickerProviderStateMixin {
  late final MapController _internalController;
  late final AnimationController _pulseController;
  bool _userPanned = false;
  bool _hasAutoFitted = false;

  MapController get _controller => widget.mapController ?? _internalController;

  @override
  void initState() {
    super.initState();
    _internalController = MapController();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
    if (!_isWidgetTestEnv) {
      _pulseController.repeat(reverse: true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_hasAutoFitted && !widget.followMechanic) {
          _hasAutoFitted = true;
          _fitRoute(resetUserPan: false);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant MotocareLiveOsmMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isWidgetTestEnv &&
        !_hasAutoFitted &&
        oldWidget.routeWaypoints.length < widget.routeWaypoints.length &&
        widget.routeWaypoints.length > 5 &&
        !_userPanned) {
      _hasAutoFitted = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.isMechanicView) {
          _fitRoute(resetUserPan: false);
        }
      });
    }

    if (widget.followMechanic &&
        !_userPanned &&
        (oldWidget.mechLat != widget.mechLat ||
            oldWidget.mechLng != widget.mechLng)) {
      try {
        if (widget.isMechanicView) {
          // Pada mode navigasi mekanik, kamera fokus ke posisi mekanik sedikit condong ke depan
          final targetLat = widget.mechLat * 0.85 + widget.userLat * 0.15;
          final targetLng = widget.mechLng * 0.85 + widget.userLng * 0.15;
          final zoom = math.max(15.5, _controller.camera.zoom);
          _controller.move(LatLng(targetLat, targetLng), zoom);
        } else {
          final midLat = (widget.mechLat + widget.userLat) / 2;
          final midLng = (widget.mechLng + widget.userLng) / 2;
          _controller.move(LatLng(midLat, midLng), _controller.camera.zoom);
        }
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    if (widget.mapController == null) {
      _internalController.dispose();
    }
    super.dispose();
  }

  void _fitRoute({bool resetUserPan = true}) {
    if (resetUserPan && mounted) {
      setState(() => _userPanned = false);
    }
    final userPt = LatLng(widget.userLat, widget.userLng);
    final mechPt = LatLng(widget.mechLat, widget.mechLng);
    final allPts = widget.routeWaypoints.isNotEmpty
        ? widget.routeWaypoints.map((p) => LatLng(p[0], p[1])).toList()
        : <LatLng>[userPt, mechPt];
    allPts.addAll(<LatLng>[userPt, mechPt]);
    try {
      final bounds = LatLngBounds.fromPoints(allPts);
      _controller.fitCamera(
        CameraFit.bounds(
          bounds: bounds,
          padding: const EdgeInsets.all(56),
          maxZoom: 16.5,
        ),
      );
    } catch (_) {
      try {
        _controller.move(userPt, 15.0);
      } catch (_) {}
    }
  }

  @override
  Widget build(BuildContext context) {
    final userPt = LatLng(widget.userLat, widget.userLng);
    final mechPt = LatLng(widget.mechLat, widget.mechLng);
    final initialCenter = widget.isArrived
        ? userPt
        : (widget.isMechanicView
            ? mechPt
            : LatLng(
                (widget.userLat + widget.mechLat) / 2,
                (widget.userLng + widget.mechLng) / 2,
              ));

    final List<LatLng> fullPts = widget.fullRouteWaypoints.length >= 2
        ? widget.fullRouteWaypoints
            .map((p) => LatLng(p[0], p[1]))
            .toList(growable: false)
        : const <LatLng>[];

    final List<LatLng> polylinePts = widget.routeWaypoints.length >= 2
        ? widget.routeWaypoints
            .map((p) => LatLng(p[0], p[1]))
            .toList(growable: false)
        : <LatLng>[mechPt, userPt];

    return Stack(
      children: <Widget>[
        Container(
          color: const Color(0xFFEAF2EE),
          child: FlutterMap(
            mapController: _controller,
            options: MapOptions(
              initialCenter: initialCenter,
              initialZoom: widget.isMechanicView ? 15.5 : 14.5,
              minZoom: 10,
              maxZoom: 18.5,
              onPositionChanged: (_, hasGesture) {
                if (hasGesture && !_userPanned) {
                  setState(() => _userPanned = true);
                }
              },
            ),
            children: <Widget>[
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.motocare.app',
                tileProvider: _isWidgetTestEnv ? _TestSafeTileProvider() : null,
              ),
              // Jejak rute keseluruhan yang telah dilalui (warna abu-abu lembut)
              if (!widget.isArrived && fullPts.length >= 2)
                PolylineLayer(
                  polylines: <Polyline>[
                    Polyline(
                      points: fullPts,
                      strokeWidth: 5.0,
                      color: const Color(0xFF94A3B8).withValues(alpha: 0.55),
                    ),
                  ],
                ),
              // Jalur rute aktif gaya Google Maps / Gojek (outline biru tua + inti biru terang)
              if (!widget.isArrived && polylinePts.length >= 2)
                PolylineLayer(
                  polylines: <Polyline>[
                    Polyline(
                      points: polylinePts,
                      strokeWidth: 8.5,
                      color: const Color(0xFF0D47A1).withValues(alpha: 0.35),
                    ),
                    Polyline(
                      points: polylinePts,
                      strokeWidth: 5.2,
                      color: const Color(0xFF1A73E8),
                    ),
                  ],
                ),
              MarkerLayer(
                markers: <Marker>[
                  // Marker Titik Jemput / Lokasi Pelanggan: Bulatan utama tepat di koordinat,
                  // label nama diletakkan di BAWAH bulatan agar posisi marker presisi & tidak menutupi garis rute.
                  Marker(
                    point: userPt,
                    width: 196,
                    height: 140,
                    alignment: Alignment.center,
                    child: SizedBox(
                      width: 196,
                      height: 140,
                      child: Stack(
                        clipBehavior: Clip.none,
                        alignment: Alignment.center,
                        children: <Widget>[
                          Positioned(
                            top: 51,
                            left: 79,
                            width: 38,
                            height: 38,
                            child: ScaleTransition(
                              scale: Tween<double>(begin: 0.94, end: 1.06).animate(
                                CurvedAnimation(
                                  parent: _pulseController,
                                  curve: Curves.easeInOut,
                                ),
                              ),
                              child: Container(
                                decoration: BoxDecoration(
                                  color: widget.isMechanicView
                                      ? AppColors.primary
                                      : AppColors.deepTeal,
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 2.5),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: (widget.isMechanicView
                                              ? AppColors.primary
                                              : AppColors.deepTeal)
                                          .withValues(alpha: 0.36),
                                      blurRadius: 10,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                                alignment: Alignment.center,
                                child: const Icon(
                                  Icons.person_pin_circle_rounded,
                                  color: Colors.white,
                                  size: 19,
                                ),
                              ),
                            ),
                          ),
                          if (widget.showPickupLabel)
                            Positioned(
                              top: 94,
                              left: 6,
                              right: 6,
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 168),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.93),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: widget.isMechanicView
                                            ? AppColors.primary
                                            : AppColors.deepTeal,
                                        width: 1.1,
                                      ),
                                      boxShadow: <BoxShadow>[
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.14),
                                          blurRadius: 4,
                                          offset: const Offset(0, 1.5),
                                        ),
                                      ],
                                    ),
                                    child: Text(
                                      widget.destinationLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: widget.isMechanicView
                                            ? AppColors.primary
                                            : AppColors.deepTeal,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  // Marker Motor / Navigasi Real-Time: Bulatan utama tepat di koordinat,
                  // label nama diletakkan di BAWAH bulatan dengan jarak aman.
                  if (!widget.isArrived)
                    Marker(
                      point: mechPt,
                      width: 196,
                      height: 140,
                      alignment: Alignment.center,
                      child: SizedBox(
                        width: 196,
                        height: 140,
                        child: Stack(
                          clipBehavior: Clip.none,
                          alignment: Alignment.center,
                          children: <Widget>[
                            Positioned(
                              top: 49,
                              left: 77,
                              width: 42,
                              height: 42,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: widget.isMechanicView
                                      ? const Color(0xFF1A73E8)
                                      : const Color(0xFFE04832),
                                  shape: BoxShape.circle,
                                  border: Border.all(color: Colors.white, width: 2.5),
                                  boxShadow: <BoxShadow>[
                                    BoxShadow(
                                      color: (widget.isMechanicView
                                              ? const Color(0xFF1A73E8)
                                              : const Color(0xFFE04832))
                                          .withValues(alpha: 0.42),
                                      blurRadius: 10,
                                      spreadRadius: 2,
                                    ),
                                  ],
                                ),
                                child: Stack(
                                  alignment: Alignment.center,
                                  children: <Widget>[
                                    Transform.rotate(
                                      angle: widget.heading * (math.pi / 180.0),
                                      child: Align(
                                        alignment: Alignment.topCenter,
                                        child: Transform.translate(
                                          offset: const Offset(0, 1),
                                          child: Container(
                                            width: 6,
                                            height: 6,
                                            decoration: const BoxDecoration(
                                              color: Colors.white,
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                    const Icon(
                                      Icons.two_wheeler_rounded,
                                      color: Colors.white,
                                      size: 19,
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            Positioned(
                              top: 96,
                              left: 4,
                              right: 4,
                              child: Center(
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(maxWidth: 176),
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(alpha: 0.93),
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: widget.isMechanicView
                                            ? const Color(0xFF1A73E8)
                                            : const Color(0xFFE04832),
                                        width: 1.1,
                                      ),
                                      boxShadow: <BoxShadow>[
                                        BoxShadow(
                                          color: Colors.black.withValues(alpha: 0.14),
                                          blurRadius: 4,
                                          offset: const Offset(0, 1.5),
                                        ),
                                      ],
                                    ),
                                    child: Text(
                                      widget.isMechanicView
                                          ? 'Posisi Anda'
                                          : ((widget.driverLabel != null &&
                                                  widget.driverLabel!.trim().isNotEmpty)
                                              ? widget.driverLabel!
                                              : (widget.mechanicName.trim().isNotEmpty
                                                  ? widget.mechanicName
                                                  : 'Montir')),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: Color(0xFF111827),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (widget.showRecenterButton)
          Positioned(
            right: 10,
            top: 10,
            child: Material(
              color: Colors.white.withValues(alpha: 0.92),
              shape: const CircleBorder(),
              elevation: 2,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _fitRoute(resetUserPan: true),
                child: const Padding(
                  padding: EdgeInsets.all(8),
                  child: Icon(
                    Icons.center_focus_strong_rounded,
                    size: 18,
                    color: AppColors.deepTeal,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Pratinjau Peta Interaktif Pemilih Lokasi berbasis OpenStreetMap (`flutter_map`).
class MotocarePickerOsmMap extends StatefulWidget {
  const MotocarePickerOsmMap({
    super.key,
    required this.latitude,
    required this.longitude,
    this.onLocationChanged,
  });

  final double latitude;
  final double longitude;
  final void Function(double newLat, double newLng)? onLocationChanged;

  @override
  State<MotocarePickerOsmMap> createState() => _MotocarePickerOsmMapState();
}

class _MotocarePickerOsmMapState extends State<MotocarePickerOsmMap> {
  final MapController _controller = MapController();

  @override
  void didUpdateWidget(covariant MotocarePickerOsmMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.latitude != widget.latitude ||
        oldWidget.longitude != widget.longitude) {
      try {
        _controller.move(
          LatLng(widget.latitude, widget.longitude),
          _controller.camera.zoom,
        );
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pin = LatLng(widget.latitude, widget.longitude);
    return Container(
      color: const Color(0xFFF4F1EA),
      child: FlutterMap(
        mapController: _controller,
        options: MapOptions(
          initialCenter: pin,
          initialZoom: 15.5,
          onTap: (_, latLng) {
            widget.onLocationChanged?.call(latLng.latitude, latLng.longitude);
          },
        ),
        children: <Widget>[
          TileLayer(
            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
            userAgentPackageName: 'com.motocare.app',
            tileProvider: _isWidgetTestEnv ? _TestSafeTileProvider() : null,
          ),
          MarkerLayer(
            markers: <Marker>[
              Marker(
                point: pin,
                width: 120,
                height: 84,
                alignment: Alignment.center,
                child: SizedBox(
                  width: 120,
                  height: 84,
                  child: Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      Positioned(
                        top: 26,
                        left: 44,
                        width: 32,
                        height: 32,
                        child: Container(
                          decoration: BoxDecoration(
                            color: AppColors.primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2.5),
                            boxShadow: <BoxShadow>[
                              BoxShadow(
                                color: AppColors.primary.withValues(alpha: 0.35),
                                blurRadius: 8,
                              ),
                            ],
                          ),
                          child: const Icon(
                            Icons.my_location_rounded,
                            color: Colors.white,
                            size: 16,
                          ),
                        ),
                      ),
                      Positioned(
                        top: 62,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white.withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: AppColors.primary),
                            ),
                            child: const Text(
                              'Titik Lokasi',
                              style: TextStyle(
                                fontSize: 9.5,
                                fontWeight: FontWeight.w800,
                                color: AppColors.primary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
