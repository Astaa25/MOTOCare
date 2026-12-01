import 'package:flutter_test/flutter_test.dart';
import 'package:motocare/core/services/user_location_service.dart';

void main() {
  group('UserLocationState Tests', () {
    test('State default berada dalam wilayah layanan Kota Lhokseumawe', () {
      const state = UserLocationState(
        latitude: 5.1801,
        longitude: 97.1396,
        cityRegency: 'Kota Lhokseumawe',
      );

      expect(state.hasLocation, isTrue);
      expect(state.isWithinServiceArea, isTrue);
    });

    test('Koordinat di luar batas Lhokseumawe & Aceh Utara terdeteksi false', () {
      const outsideState = UserLocationState(
        latitude: -6.2088, // Jakarta
        longitude: 106.8456,
        cityRegency: 'Jakarta Pusat',
      );

      expect(outsideState.isWithinServiceArea, isFalse);
    });

    test('Kabupaten Aceh Utara terdeteksi dalam wilayah layanan', () {
      const acehUtaraState = UserLocationState(
        latitude: 5.0500,
        longitude: 97.0500,
        cityRegency: 'Kabupaten Aceh Utara',
      );

      expect(acehUtaraState.isWithinServiceArea, isTrue);
    });

    test('copyWith memperbarui nilai dengan benar', () {
      const initial = UserLocationState(
        status: LocationStatus.initial,
        formattedAddress: 'Alamat Awal',
      );

      final updated = initial.copyWith(
        status: LocationStatus.success,
        formattedAddress: 'Alamat Baru',
        latitude: 5.18,
      );

      expect(updated.status, LocationStatus.success);
      expect(updated.formattedAddress, 'Alamat Baru');
      expect(updated.latitude, 5.18);
    });

    test('UserLocationNotifier berawal dari initial tanpa koordinat Banda Sakti terhardcode', () {
      final notifier = UserLocationNotifier(UserLocationService());

      expect(notifier.state.status, LocationStatus.initial);
      expect(notifier.state.hasLocation, isFalse);
      expect(notifier.state.formattedAddress, isNull);
      expect(notifier.state.cityRegency, isEmpty);
    });

    test('setManualLocation di luar wilayah menandai outOfServiceArea', () {
      final notifier = UserLocationNotifier(UserLocationService());
      notifier.setManualLocation(
        address: 'Jl. Gatot Subroto, Medan',
        cityRegency: 'Kota Medan',
        latitude: 3.5952,
        longitude: 98.6722,
      );

      expect(notifier.state.status, LocationStatus.outOfServiceArea);
      expect(notifier.state.isWithinServiceArea, isFalse);
      expect(notifier.state.formattedAddress, 'Jl. Gatot Subroto, Medan');
    });

    test('isInCoverageBounds memvalidasi koordinat di dalam & luar cakupan', () {
      expect(UserLocationService.isInCoverageBounds(5.1801, 97.1396), isTrue);
      expect(UserLocationService.isInCoverageBounds(-6.2088, 106.8456), isFalse);
      expect(UserLocationService.isInCoverageBounds(3.5952, 98.6722), isFalse);
    });
  });
}

