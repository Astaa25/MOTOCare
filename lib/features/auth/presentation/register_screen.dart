import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/validators.dart';
import '../../../core/widgets/animated_effects.dart';
import '../../../core/widgets/app_back_button.dart';
import '../../../core/widgets/app_background.dart';
import '../../../core/widgets/app_dialogs.dart';
import '../../../core/widgets/app_text_field.dart';
import '../../../core/widgets/primary_button.dart';
import 'auth_state_provider.dart';

/// Layar Registrasi Pengguna Baru MotoCare sesuai PRD M2 & Bagian 6.7
class RegisterScreen extends ConsumerStatefulWidget {
  const RegisterScreen({super.key});

  @override
  ConsumerState<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends ConsumerState<RegisterScreen> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _phoneController;
  late final TextEditingController _emailController;
  late final TextEditingController _passwordController;
  String _selectedRole = 'owner';

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController();
    _phoneController = TextEditingController();
    _emailController = TextEditingController();
    _passwordController = TextEditingController();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _handleRegister() async {
    if (!_formKey.currentState!.validate()) return;

    final success = await ref.read(authStateProvider.notifier).signUp(
          email: _emailController.text,
          password: _passwordController.text,
          fullName: _nameController.text,
          phone: _phoneController.text,
          role: _selectedRole,
        );

    if (success && mounted) {
      AppToast.showSuccess(context, 'Akun berhasil dibuat. Selamat datang di MotoCare!');
      context.go('/home');
    }
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authStateProvider);

    return Scaffold(
      appBar: AppBar(
        leading: const AppBarBackButton(fallbackRoute: '/login'),
        title: const Text('Daftar Akun'),
      ),
      body: AppBackground(
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: Form(
                  key: _formKey,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  AnimatedEntrance(
                    index: 0,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        Text(
                          'Mulai Rawat Motor Anda',
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                fontSize: 22,
                                fontWeight: FontWeight.w800,
                              ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Daftar untuk menikmati kemudahan pengingat servis otomatis dan bantuan montir.',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                color: AppColors.textSecondary,
                              ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),

                  if (authState.errorMessage != null) ...<Widget>[
                    Container(
                      key: const Key('register_error_banner'),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFEBEE),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: AppColors.error.withValues(alpha: 0.3)),
                      ),
                      child: Text(
                        authState.errorMessage!,
                        style: const TextStyle(
                          color: AppColors.error,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],

                  // Form Fields
                  AnimatedEntrance(
                    index: 1,
                    child: Column(
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Expanded(
                              child: ChoiceChip(
                                key: const Key('register_role_owner_chip'),
                                label: const Center(child: Text('Pemilik Motor')),
                                selected: _selectedRole == 'owner',
                                onSelected: (_) =>
                                    setState(() => _selectedRole = 'owner'),
                                selectedColor: AppColors.primary.withValues(alpha: 0.16),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: ChoiceChip(
                                key: const Key('register_role_mechanic_chip'),
                                label: const Center(child: Text('Mekanik Mitra')),
                                selected: _selectedRole == 'mechanic',
                                onSelected: (_) =>
                                    setState(() => _selectedRole = 'mechanic'),
                                selectedColor: AppColors.primary.withValues(alpha: 0.16),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),

                        AppTextField(
                          key: const Key('register_name_field'),
                          controller: _nameController,
                          label: 'Nama Lengkap',
                          hint: 'Contoh: Abrar Astafaraiz',
                          prefixIcon: Icons.person_outline_rounded,
                          validator: AppValidators.validateFullName,
                        ),
                        const SizedBox(height: 12),

                        AppTextField(
                          key: const Key('register_phone_field'),
                          controller: _phoneController,
                          label: 'Nomor Telepon (WhatsApp)',
                          hint: 'Contoh: 081234567890',
                          keyboardType: TextInputType.phone,
                          prefixIcon: Icons.phone_outlined,
                          validator: AppValidators.validatePhone,
                        ),
                        const SizedBox(height: 12),

                        AppTextField(
                          key: const Key('register_email_field'),
                          controller: _emailController,
                          label: 'Alamat Email',
                          hint: 'nama@domain.com',
                          keyboardType: TextInputType.emailAddress,
                          prefixIcon: Icons.email_outlined,
                          validator: AppValidators.validateEmail,
                        ),
                        const SizedBox(height: 12),

                        AppTextField(
                          key: const Key('register_password_field'),
                          controller: _passwordController,
                          label: 'Kata Sandi',
                          hint: 'Minimal 8 karakter kombinasi huruf dan angka',
                          isPassword: true,
                          textInputAction: TextInputAction.done,
                          prefixIcon: Icons.lock_outline_rounded,
                          validator: AppValidators.validatePassword,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Tombol Daftar
                  AnimatedEntrance(
                    index: 2,
                    child: PrimaryButton(
                      key: const Key('register_submit_button'),
                      label: 'Daftar Sekarang',
                      isLoading: authState.isLoading,
                      onPressed: _handleRegister,
                    ),
                  ),
                  const SizedBox(height: 20),

                  // Tautan Masuk
                  Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      const Text(
                        'Sudah memiliki akun? ',
                        style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
                      ),
                      BouncingWidget(
                        onTap: () =>
                            safeNavigateBack(context, fallbackRoute: '/login'),
                        hoverScale: 1.03,
                        child: const Text(
                          'Masuk',
                          style: TextStyle(
                            color: AppColors.primaryText,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            ),
          ),
        ),
        ),
      ),
    );
  }
}
