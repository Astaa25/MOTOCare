import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:motocare/core/theme/app_theme.dart';
import 'package:motocare/features/auth/presentation/auth_state_provider.dart';
import 'package:motocare/features/help_requests/data/mock_help_request_repository.dart';
import 'package:motocare/features/help_requests/domain/mechanic.dart';
import 'package:motocare/features/help_requests/domain/request_status.dart';
import 'package:motocare/features/help_requests/domain/service_request.dart';
import 'package:motocare/features/help_requests/presentation/help_requests_providers.dart';
import 'package:motocare/features/help_requests/presentation/live_tracking_screen.dart';
import 'package:motocare/features/help_requests/presentation/widgets/simulated_mechanic_tracking_card.dart';
import 'package:motocare/features/home/presentation/mechanic_home_screen.dart';
import 'package:motocare/features/home/presentation/mechanic_navigation_screen.dart';
import 'package:motocare/features/profile/domain/user_profile.dart';

void main() {
  final testMechanicProfile = UserProfile(
    id: 'mech-001',
    email: 'budi.mekanik@motocare.id',
    fullName: 'Budi Santoso',
    phone: '081269112202',
    role: 'mechanic',
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
  );

  final assignedMechanic = Mechanic(
    id: 'mech-01',
    profileId: 'mech-001',
    name: 'Budi Santoso',
    phone: '081269112202',
    workshopName: 'Bengkel Resmi Alfa Scorpii Cunda',
    latitude: 5.1678,
    longitude: 97.1325,
    createdAt: DateTime(2026, 1, 1),
  );

  final testOrderOtw = ServiceRequest(
    id: 'req-nav-01',
    userId: 'user-01',
    motorcycleId: 'motor-01',
    motorcycleName: 'Honda Vario 160 CBS',
    issueCategory: 'Mesin Mogok',
    issueDescription: 'Motor tiba-tiba mati di Simpang Elak',
    latitude: 5.1782,
    longitude: 97.1390,
    addressText: 'Jl. Merdeka Barat No. 45, Banda Sakti',
    cityRegency: 'Kota Lhokseumawe',
    landmark: 'Dekat Tugu Simpang Elak',
    contactPhone: '081269112233',
    status: RequestStatus.onTheWay,
    createdAt: DateTime.now(),
    expiresAt: DateTime.now().add(const Duration(minutes: 15)),
    mechanicId: 'mech-01',
    mechanic: assignedMechanic,
    isDemo: false,
  );

  group('Pengujian Rute Real-Time POV Mekanik & POV Pelanggan', () {
    testWidgets('MechanicHomeScreen menampilkan kartu rute live & tombol navigasi setelah order diterima', (tester) async {
      tester.view.physicalSize = const Size(500, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWith((ref) => testMechanicProfile),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const MechanicHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Sebelum diterima: belum ada kartu rute navigasi live
      expect(find.byKey(const Key('mechanic_embedded_live_route_card')), findsNothing);

      // Terima panggilan
      await tester.tap(find.text('Terima Panggilan'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Konfirmasi Terima'));
      await tester.pumpAndSettle();

      // Setelah diterima: kartu peta rute real-time & tombol navigasi langsung muncul
      expect(find.byKey(const Key('mechanic_embedded_live_route_card')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_embedded_osm_map')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_open_full_navigation_button')), findsOneWidget);
      expect(find.byKey(const Key('open_mechanic_route_button')), findsOneWidget);
    });

    testWidgets('MechanicNavigationScreen menampilkan peta full-screen, banner belokan, & aksi OTW', (tester) async {
      tester.view.physicalSize = const Size(420, 860);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWith((ref) => testMechanicProfile),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: MechanicNavigationScreen(orderOverride: testOrderOtw),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('mechanic_fullscreen_osm_map')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_turn_banner')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_recenter_self_button')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_recenter_customer_button')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_fit_route_button')), findsOneWidget);
      expect(find.byKey(const Key('mechanic_external_gmaps_button')), findsOneWidget);
      expect(find.text('Tiba di Lokasi & Tangani Kerusakan'), findsOneWidget);
    });

    testWidgets('POV Pelanggan: SimulatedMechanicTrackingCard punya instruksi rute & tombol Peta Penuh ke LiveTrackingScreen', (tester) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final repo = MockHelpRequestRepository(initialRequests: [testOrderOtw]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            helpRequestRepositoryProvider.overrideWithValue(repo),
            helpRequestDetailProvider('req-nav-01').overrideWith((ref) => Future.value(testOrderOtw)),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              body: SingleChildScrollView(
                child: SimulatedMechanicTrackingCard(request: testOrderOtw),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byKey(const Key('embedded_tracking_route_banner')), findsOneWidget);
      final fullBtn = find.byKey(const Key('open_fullscreen_live_tracking_button'));
      expect(fullBtn, findsOneWidget);

      await tester.tap(fullBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));

      expect(find.byType(LiveTrackingScreen), findsOneWidget);
      expect(find.byKey(const Key('live_tracking_route_banner')), findsOneWidget);
    });
  });
}

