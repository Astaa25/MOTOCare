import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:motocare/core/theme/app_theme.dart';
import 'package:motocare/core/widgets/motocare_osm_map.dart';
import 'package:motocare/core/widgets/motorcycle_visual.dart';
import 'package:motocare/features/motorcycles/data/mock_motorcycle_repository.dart';
import 'package:motocare/features/motorcycles/presentation/add_edit_motorcycle_screen.dart';
import 'package:motocare/features/motorcycles/presentation/motorcycle_detail_screen.dart';
import 'package:motocare/features/motorcycles/presentation/motorcycle_providers.dart';
import 'package:motocare/features/motorcycles/presentation/motorcycles_screen.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('id_ID', null);
  });

  group('Pengujian Motor Aktif, Plat Kapital Otomatis, Visual Warna Dinamis, & Marker Peta', () {
    test('MockMotorcycleRepository menjaga motor aktif awal saat menambah motor ke-2+', () async {
      final repo = MockMotorcycleRepository(populateDemoData: false);
      addTearDown(repo.dispose);

      final motor1 = (await repo.addMotorcycle(
        userId: 'user-a',
        brand: 'Honda',
        model: 'Vario 160',
        productionYear: 2023,
        licensePlate: 'bk 1111 aa',
        currentMileage: 5000,
        color: 'Biru Navy',
      )).dataOrNull!;

      expect(motor1.isActive, isTrue);
      expect(motor1.licensePlate, 'BK 1111 AA');

      // Tambah motor ke-2 TANPA setAsActive -> motor pertama tetap aktif!
      final motor2 = (await repo.addMotorcycle(
        userId: 'user-a',
        brand: 'Yamaha',
        model: 'NMAX 155',
        productionYear: 2024,
        licensePlate: 'Bk 2222 Bb',
        currentMileage: 1200,
        color: 'Putih Mutiara',
      )).dataOrNull!;

      expect(motor2.isActive, isFalse);
      expect(motor2.licensePlate, 'BK 2222 BB');

      final activeBeforeSwitch = (await repo.getActiveMotorcycle(userId: 'user-a')).dataOrNull!;
      expect(activeBeforeSwitch.id, motor1.id);

      // Pindah motor aktif secara eksplisit
      final switched = (await repo.setActiveMotorcycle(
        userId: 'user-a',
        motorcycleId: motor2.id,
      )).dataOrNull!;
      expect(switched.isActive, isTrue);

      final activeAfterSwitch = (await repo.getActiveMotorcycle(userId: 'user-a')).dataOrNull!;
      expect(activeAfterSwitch.id, motor2.id);

      // Hapus motor aktif mempromosikan sisa motor agar tidak orphan
      await repo.deleteMotorcycle(motor2.id);
      final remainingActive = (await repo.getActiveMotorcycle(userId: 'user-a')).dataOrNull!;
      expect(remainingActive.id, motor1.id);
      expect(remainingActive.isActive, isTrue);
    });

    test('resolveMotorcycleBodyStyle memilih siluet unik sesuai kategori dan model motor', () {
      expect(
        resolveMotorcycleBodyStyle(brand: 'Yamaha', model: 'NMAX 155'),
        MotorcycleBodyStyle.maxiScooter,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Honda', model: 'Scoopy Prestige'),
        MotorcycleBodyStyle.retroScooter,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Honda', model: 'Vario 160'),
        MotorcycleBodyStyle.sportyScooter,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Honda', model: 'CBR150R'),
        MotorcycleBodyStyle.sportFairing,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Yamaha', model: 'Vixion R'),
        MotorcycleBodyStyle.sportNaked,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Honda', model: 'CRF150L'),
        MotorcycleBodyStyle.trailDualSport,
      );
      expect(
        resolveMotorcycleBodyStyle(brand: 'Honda', model: 'Supra X 125'),
        MotorcycleBodyStyle.cubUnderbone,
      );
    });

    testWidgets('AddEditMotorcycleScreen: Ketikan plat huruf kecil langsung menjadi KAPITAL & warna mengubah preview visual',
        (tester) async {
      tester.view.physicalSize = const Size(600, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final repo = MockMotorcycleRepository(populateDemoData: false);
      // Isi 1 motor aktif terlebih dahulu agar switch 'Jadikan motor utama (aktif)' muncul saat tambah ke-2
      final firstMotor = (await repo.addMotorcycle(
        userId: 'demo-user-id',
        brand: 'Honda',
        model: 'BeAT Deluxe',
        productionYear: 2022,
        licensePlate: 'BL 1000 XX',
        currentMileage: 9000,
        color: 'Hitam Doff',
      )).dataOrNull!;
      expect(firstMotor.isActive, isTrue);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            motorcycleRepositoryProvider.overrideWithValue(repo),
          ],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const AddEditMotorcycleScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verifikasi widget visual dinamis dirender
      expect(find.byType(MotorcycleVisual), findsOneWidget);

      // Pilih warna Biru Navy dan Merah Crimson secara langsung -> preview teks dan visual diperbarui
      await tester.tap(find.text('Biru Navy'));
      await tester.pump();
      expect(find.byType(MotorcycleVisual), findsOneWidget);

      // Masukkan merek, model, tahun, plat huruf kecil 'bk 1234 ab', dan KM
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contoh: Honda, Yamaha, Suzuki'),
        'Yamaha',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contoh: Vario 160, NMAX 155, Beat'),
        'NMAX 155',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contoh: 2022'),
        '2024',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contoh: BL 1234 AB'),
        'bk 1234 ab',
      );
      await tester.pump();

      // Pastikan field controller menampilkan 'BK 1234 AB' real-time saat diketik
      expect(find.text('BK 1234 AB'), findsOneWidget);

      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contoh: 12500'),
        '4500',
      );

      // Submit tanpa mengubah switch 'Jadikan motor utama (aktif)'
      await tester.ensureVisible(find.byKey(const Key('submit_motorcycle_button')));
      await tester.tap(find.byKey(const Key('submit_motorcycle_button')));
      await tester.pumpAndSettle();

      expect(find.text('Motor Berhasil Ditambahkan'), findsOneWidget);
      await tester.tap(find.text('Selesai'));
      await tester.pumpAndSettle();

      final allMotors = (await repo.getMotorcycles(userId: 'demo-user-id')).dataOrNull!;
      expect(allMotors.length, 2);
      final active = (await repo.getActiveMotorcycle(userId: 'demo-user-id')).dataOrNull!;
      // Motor pertama HARUS tetap menjadi motor aktif
      expect(active.id, firstMotor.id);
      final addedSecond = allMotors.firstWhere((m) => m.licensePlate == 'BK 1234 AB');
      expect(addedSecond.color, 'Biru Navy');
      expect(addedSecond.isActive, isFalse);
    });

    testWidgets('MotorcyclesScreen & MotorcycleDetailScreen mendukung tombol Jadikan Motor Aktif',
        (tester) async {
      tester.view.physicalSize = const Size(500, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final repo = MockMotorcycleRepository(populateDemoData: false);
      final motor1 = (await repo.addMotorcycle(
        userId: 'demo-user-id',
        brand: 'Honda',
        model: 'Vario 160',
        productionYear: 2023,
        licensePlate: 'BK 1111 AA',
        currentMileage: 5000,
        color: 'Merah Crimson',
      )).dataOrNull!;
      final motor2 = (await repo.addMotorcycle(
        userId: 'demo-user-id',
        brand: 'Yamaha',
        model: 'NMAX 155',
        productionYear: 2024,
        licensePlate: 'BK 2222 BB',
        currentMileage: 1200,
        color: 'Putih Mutiara',
      )).dataOrNull!;

      await tester.pumpWidget(
        ProviderScope(
          key: const Key('scope_list'),
          overrides: [motorcycleRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: const MotorcyclesScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Motor Aktif'), findsOneWidget);
      expect(find.text('Jadikan Motor Aktif'), findsOneWidget);

      await tester.tap(find.text('Jadikan Motor Aktif'));
      await tester.pumpAndSettle();

      final newActive = (await repo.getActiveMotorcycle(userId: 'demo-user-id')).dataOrNull!;
      expect(newActive.id, motor2.id);

      // Verifikasi Detail motor1 kini memiliki tombol Jadikan Motor Aktif
      await tester.pumpWidget(
        ProviderScope(
          key: const Key('scope_detail'),
          overrides: [motorcycleRepositoryProvider.overrideWithValue(repo)],
          child: MaterialApp(
            theme: AppTheme.lightTheme,
            home: MotorcycleDetailScreen(motorcycleId: motor1.id),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('set_active_motorcycle_button')),
        200.0,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byKey(const Key('set_active_motorcycle_button')), findsOneWidget);
    });

    testWidgets('MotocareLiveOsmMap merender marker lingkaran di titik koordinat dan label di bawah bulatan',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 400,
              child: MotocareLiveOsmMap(
                userLat: 3.5952,
                userLng: 98.6722,
                mechLat: 3.6012,
                mechLng: 98.6805,
                heading: 45.0,
                isArrived: false,
                mechanicName: 'Bang Rudi Pratama',
                destinationLabel: 'Titik Jemput',
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Bang Rudi Pratama'), findsOneWidget);
      expect(find.text('Titik Jemput'), findsOneWidget);
      expect(find.byIcon(Icons.two_wheeler_rounded), findsOneWidget);
      expect(find.byIcon(Icons.person_pin_circle_rounded), findsOneWidget);
    });
  });
}
