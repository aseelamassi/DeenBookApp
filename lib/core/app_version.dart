import 'package:flutter/services.dart';

/// The installed version can differ from pubspec when a store build overrides it.
Future<String?> installedVersion() async {
  try {
    final data = await const MethodChannel(
      'deenbook/app_info',
    ).invokeMapMethod<String, String>('version');
    final name = data?['name']?.trim();
    final build = data?['build']?.trim();
    if (name == null || name.isEmpty) return null;
    return build == null || build.isEmpty ? name : '$name+$build';
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}
