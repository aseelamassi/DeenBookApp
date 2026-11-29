import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/session.dart';

const privacySite = 'https://deenbook-admin.runasp.net';
final privacyWebUri = Uri.parse('$privacySite/privacy-policy');
final deletionWebUri = Uri.parse('$privacySite/delete-account');

Future<void> openPrivacyWeb(BuildContext context, Uri uri) async {
  try {
    if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
  } catch (_) {}
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('تعذر فتح الرابط: $uri')));
  }
}

class PrivacyLinks extends StatelessWidget {
  const PrivacyLinks({super.key});
  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    children: [
      TextButton(onPressed: () => Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const PrivacyScreen())),
        child: const Text('سياسة الخصوصية')),
      TextButton(onPressed: () => openPrivacyWeb(context, deletionWebUri),
        child: const Text('طلب حذف الحساب والبيانات')),
    ],
  );
}

class PrivacyScreen extends StatefulWidget {
  const PrivacyScreen({super.key});
  @override
  State<PrivacyScreen> createState() => _PrivacyScreenState();
}

class _PrivacyScreenState extends State<PrivacyScreen> {
  Map<String, dynamic>? policy;
  bool loading = true;
  bool cached = false;
  String? error;
  bool initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!initialized) {
      initialized = true;
      load();
    }
  }

  Future<void> load() async {
    final api = Scope.of(context).api;
    setState(() { loading = true; error = null; });
    final client = Dio(BaseOptions(
      baseUrl: api.dio.options.baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 15),
      followRedirects: false,
    ));
    try {
      final response = await client.get('/api/privacy-policy');
      final value = Map<String, dynamic>.from(response.data as Map);
      if (value['content'] is! String || (value['content'] as String).trim().isEmpty) {
        throw const FormatException('Invalid policy');
      }
      try { await api.storage.write('public.privacyPolicy.v1', jsonEncode(value)); } catch (_) {}
      if (mounted) setState(() { policy = value; cached = false; });
    } catch (_) {
      Map<String, dynamic>? saved;
      try {
        final raw = await api.storage.read('public.privacyPolicy.v1');
        if (raw != null) saved = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      } catch (_) {}
      if (mounted) setState(() {
        policy = saved ?? policy;
        cached = policy != null;
        error = 'تعذر تحديث السياسة. تحقق من اتصال الإنترنت.';
      });
    } finally {
      client.close();
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('سياسة الخصوصية')),
    body: ListView(padding: const EdgeInsets.all(20), children: [
      if (loading) const LinearProgressIndicator(),
      if (error != null) Text(error!),
      if (cached) const Text('نسخة محفوظة؛ قد لا تكون الأحدث.'),
      if (policy != null) ...[
        Text('${policy!['title'] ?? 'سياسة الخصوصية'}',
          style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text('آخر تحديث: ${('${policy!['updatedAtUtc'] ?? ''}').split('T').first}'),
        const SizedBox(height: 12),
        SelectableText('${policy!['content']}'),
      ],
      if (!loading) TextButton(onPressed: load, child: const Text('تحديث السياسة')),
      TextButton(onPressed: () => openPrivacyWeb(context, privacyWebUri),
        child: const Text('عرض السياسة على الموقع')),
      TextButton(onPressed: () => openPrivacyWeb(context, deletionWebUri),
        child: const Text('طلب حذف الحساب والبيانات')),
    ]),
  );
}
