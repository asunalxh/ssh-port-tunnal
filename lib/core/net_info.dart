import 'dart:io';

/// 判断绑定地址是否只允许本机访问。
///
/// `0.0.0.0` / `::` / `*` 表示监听所有网卡，属于允许局域网访问。
bool isLoopbackBind(String address) {
  final value = address.trim().toLowerCase();
  if (value.isEmpty) return true;
  if (value == 'localhost' || value == '::1' || value == '[::1]') return true;
  if (value == '0.0.0.0' || value == '::' || value == '*') return false;
  if (value.startsWith('127.')) return true;
  return false;
}

Future<String?>? _cachedLanIpFuture;
String? _cachedLanIp;
DateTime? _lastLanLookupAt;

/// 返回一个适合给同一局域网设备使用的本机 IPv4 地址。
///
/// 优先私有网段（192.168.x / 10.x / 172.16-31.x），其次任意非回环地址。
/// 成功结果永久缓存；没取到时 30 秒后允许重试（例如启动后才连上 Wi-Fi）。
Future<String?> localLanIpv4() {
  final existing = _cachedLanIpFuture;
  if (existing != null) {
    // 成功结果永远复用同一个 Future，避免 FutureBuilder 每次 build 都拿到
    // 新 Future 而反复重建。
    if (_cachedLanIp != null) return existing;
    final last = _lastLanLookupAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 30)) {
      return existing;
    }
  }
  _lastLanLookupAt = DateTime.now();
  final future = _lookupLanIpv4();
  _cachedLanIpFuture = future;
  future.then((value) {
    if (value != null) _cachedLanIp = value;
  });
  return future;
}

Future<String?> _lookupLanIpv4() async {
  try {
    String? fallback;
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (address.isLoopback || address.isLinkLocal) continue;
        final ip = address.address;
        if (_isPrivateIpv4(ip)) return ip;
        fallback ??= ip;
      }
    }
    return fallback;
  } catch (_) {
    return null;
  }
}

bool _isPrivateIpv4(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return false;
  final a = int.tryParse(parts[0]);
  final b = int.tryParse(parts[1]);
  if (a == null || b == null) return false;
  if (a == 10) return true;
  if (a == 192 && b == 168) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  return false;
}
