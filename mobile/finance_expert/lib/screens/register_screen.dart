import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/finance_repository.dart';
import '../services/api_client.dart';
import '../services/auth_service.dart';
import '../theme/app_colors.dart';
import '../widgets/common.dart';
import 'main_screen.dart';

/// 2 Adımlı Kayıt Ol ekranı:
///   1) Ad soyad, e-posta, şifre girişi -> 6 haneli doğrulama kodu gönderimi
///   2) E-posta doğrulama kodu onayı -> POST /api/v1/users/register
class RegisterScreen extends StatefulWidget {
  const RegisterScreen({super.key});

  @override
  State<RegisterScreen> createState() => _RegisterScreenState();
}

class _RegisterScreenState extends State<RegisterScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _password2Controller = TextEditingController();
  final TextEditingController _codeController = TextEditingController();

  bool _loading = false;
  bool _obscure = true;
  bool _codeSent = false;
  String? _error;
  String? _infoMessage;
  String? _inAppDevCode;
  int _resendCooldown = 0;
  Timer? _cooldownTimer;

  @override
  void initState() {
    super.initState();
    _passwordController.addListener(() => setState(() {}));
    _emailController.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _password2Controller.dispose();
    _codeController.dispose();
    super.dispose();
  }

  void _startCooldown() {
    _cooldownTimer?.cancel();
    setState(() => _resendCooldown = 60);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_resendCooldown <= 1) {
        t.cancel();
        setState(() => _resendCooldown = 0);
      } else {
        setState(() => _resendCooldown--);
      }
    });
  }

  String? _validateStep1() {
    final String name = _nameController.text.trim();
    final String email = _emailController.text.trim().toLowerCase();
    final String password = _passwordController.text;
    if (name.length < 2) return 'Ad soyad en az 2 karakter olmalı.';
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      return 'Geçerli bir e-posta adresi girin.';
    }
    if (password.length < 12) return 'Şifre en az 12 karakter olmalı.';
    if (password != _password2Controller.text) return 'Şifreler eşleşmiyor.';
    return null;
  }

  Future<void> _sendCode() async {
    final String? problem = _validateStep1();
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _infoMessage = null;
    });
    try {
      final Map<String, dynamic> res = await FinanceRepository.instance
          .sendEmailVerificationCode(_emailController.text);
      if (!mounted) return;
      final String mode = (res['delivery_mode'] ?? 'email').toString();
      final String? devCode = res['dev_code']?.toString();
      setState(() {
        _codeSent = true;
        _inAppDevCode = mode == 'in_app' ? devCode : null;
        _infoMessage = (res['message'] ??
                '6 haneli doğrulama kodu e-posta adresinize gönderildi.')
            .toString();
      });
      _startCooldown();
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Doğrulama kodu gönderilemedi, tekrar deneyin.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _verifyAndRegister() async {
    final String code = _codeController.text.trim();
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'Lütfen 6 haneli doğrulama kodunu girin.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bool verified = await FinanceRepository.instance.verifyEmailCode(
        email: _emailController.text,
        code: code,
      );
      if (!verified) {
        setState(() => _error = 'Doğrulama kodu onaylanamadı.');
        return;
      }
      await AuthService.instance.register(
        _nameController.text,
        _emailController.text,
        _passwordController.text,
      );
      if (!mounted) return;
      Navigator.of(context).pushAndRemoveUntil(
        MaterialPageRoute(builder: (_) => const MainScreen()),
        (route) => false,
      );
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } catch (_) {
      setState(() => _error = 'Kayıt tamamlanamadı, tekrar deneyin.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final int pwLen = _passwordController.text.length;
    final double pwStrength = (pwLen / 12.0).clamp(0.0, 1.0);
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const BackSquareButton(),
                  const Spacer(),
                  Pill(
                    text: _codeSent ? 'Adım 2 / 2' : 'Adım 1 / 2',
                    color: AppColors.accent,
                  ),
                ],
              ),
              const SizedBox(height: 24),
              const Text(
                'FINANCE EXPERT',
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.6,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _codeSent ? 'E-postanızı doğrulayın' : 'Hesap oluşturun',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _codeSent
                    ? '${_emailController.text.trim().toLowerCase()} adresine gönderilen 6 haneli kodu girin.'
                    : 'Yeni hesaplar 100.000 ₺ sanal bakiyeyle başlar.',
                style: TextStyle(color: AppColors.muted, fontSize: 14),
              ),
              const SizedBox(height: 28),
              if (!_codeSent) ...[
                _label('Ad Soyad'),
                TextField(
                  controller: _nameController,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  autofillHints: const [AutofillHints.name],
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: _decoration(
                    'Adınız ve soyadınız',
                    Icons.person_outline_rounded,
                  ),
                ),
                const SizedBox(height: 18),
                _label('E-posta Adresi'),
                TextField(
                  controller: _emailController,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  autocorrect: false,
                  autofillHints: const [AutofillHints.email],
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: _decoration(
                    'ornek@eposta.com',
                    Icons.email_outlined,
                  ).copyWith(
                    suffixIcon: _emailController.text.isNotEmpty
                        ? IconButton(
                            onPressed: _emailController.clear,
                            icon: Icon(
                              Icons.close_rounded,
                              color: AppColors.subtle,
                              size: 18,
                            ),
                          )
                        : null,
                  ),
                ),
                const SizedBox(height: 18),
                _label('Şifre'),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscure,
                  textInputAction: TextInputAction.next,
                  style: TextStyle(color: AppColors.textPrimary),
                  decoration: _decoration(
                    'En az 12 karakter',
                    Icons.lock_outline_rounded,
                  ).copyWith(
                    suffixIcon: IconButton(
                      onPressed: () => setState(() => _obscure = !_obscure),
                      icon: Icon(
                        _obscure
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                        color: AppColors.subtle,
                        size: 20,
                      ),
                    ),
                  ),
                ),
                if (pwLen > 0) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: pwStrength,
                            minHeight: 4,
                            backgroundColor: AppColors.border,
                            valueColor: AlwaysStoppedAnimation<Color>(
                              pwLen >= 12
                                  ? AppColors.accent
                                  : pwLen >= 8
                                      ? AppColors.warning
                                      : AppColors.negative,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        pwLen >= 12 ? 'Güçlü ($pwLen)' : '$pwLen / 12 karakter',
                        style: TextStyle(
                          color: pwLen >= 12
                              ? AppColors.accent
                              : AppColors.muted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 18),
                _label('Şifre (tekrar)'),
                TextField(
                  controller: _password2Controller,
                  obscureText: _obscure,
                  textInputAction: TextInputAction.done,
                  style: TextStyle(color: AppColors.textPrimary),
                  onSubmitted: (_) => _loading ? null : _sendCode(),
                  decoration: _decoration(
                    'Şifrenizi tekrar girin',
                    Icons.lock_outline_rounded,
                  ),
                ),
              ] else ...[
                if (_infoMessage != null) ...[
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.accent.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: AppColors.accent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.mark_email_read_outlined,
                              color: AppColors.accent,
                              size: 19,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _infoMessage!,
                                style: TextStyle(
                                  color: AppColors.textPrimary,
                                  fontSize: 13,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_inAppDevCode != null) ...[
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              vertical: 10,
                              horizontal: 12,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.background,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: AppColors.border),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Doğrulama Kodunuz:',
                                  style: TextStyle(
                                    color: AppColors.muted,
                                    fontSize: 12.5,
                                  ),
                                ),
                                Text(
                                  _inAppDevCode!,
                                  style: const TextStyle(
                                    color: AppColors.accent,
                                    fontSize: 20,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 4,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                ],
                _label('6 Haneli Doğrulama Kodu'),
                TextField(
                  controller: _codeController,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  onSubmitted: (_) => _loading ? null : _verifyAndRegister(),
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 24,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 10,
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    hintText: '000000',
                    hintStyle: TextStyle(
                      color: AppColors.subtle,
                      fontSize: 24,
                      letterSpacing: 10,
                    ),
                    filled: true,
                    fillColor: AppColors.card,
                    contentPadding: const EdgeInsets.symmetric(vertical: 16),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide(color: AppColors.border),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: const BorderSide(
                        color: AppColors.accent,
                        width: 1.5,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    TextButton(
                      onPressed: _loading
                          ? null
                          : () => setState(() {
                              _codeSent = false;
                              _codeController.clear();
                              _error = null;
                            }),
                      child: Text(
                        'E-postayı Değiştir',
                        style: TextStyle(
                          color: AppColors.muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: (_loading || _resendCooldown > 0)
                          ? null
                          : _sendCode,
                      child: Text(
                        _resendCooldown > 0
                            ? 'Tekrar gönder ($_resendCooldown sn)'
                            : 'Kodu Tekrar Gönder',
                        style: const TextStyle(
                          color: AppColors.accent,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 16),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.negative.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: AppColors.negative.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        color: AppColors.negative,
                        size: 18,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            color: AppColors.negative,
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 26),
              SizedBox(
                width: double.infinity,
                height: 54,
                child: ElevatedButton(
                  onPressed: _loading
                      ? null
                      : (_codeSent ? _verifyAndRegister : _sendCode),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    disabledBackgroundColor: const Color(0xFF0E8F68),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  child: _loading
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.4,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          _codeSent
                              ? 'Doğrula ve Hesabı Oluştur'
                              : 'Doğrulama Kodu Gönder',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(
        color: AppColors.textPrimary,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  InputDecoration _decoration(String hint, IconData icon) => InputDecoration(
    hintText: hint,
    hintStyle: TextStyle(color: AppColors.subtle, fontSize: 14),
    prefixIcon: Icon(icon, color: AppColors.subtle, size: 20),
    filled: true,
    fillColor: AppColors.card,
    contentPadding: const EdgeInsets.symmetric(vertical: 16),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(color: AppColors.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: const BorderSide(color: AppColors.accent, width: 1.5),
    ),
  );
}
