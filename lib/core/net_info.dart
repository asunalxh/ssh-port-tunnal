import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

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

/// 常见的虚拟网卡前缀/关键字，在挑选局域网地址时降权处理，
/// 避免优先返回 Docker (`172.17.0.1`)、WSL 或 VPN 虚拟地址。
const List<String> _virtualInterfaceHints = <String>[
  'docker',
  'br-',
  'veth',
  'virbr',
  'vmnet',
  'vbox',
  'wsl',
  'vethernet',
  'hyper-v',
  'tailscale',
  'utun',
  'tun',
  'tap',
  'wg',
  'zerotier',
  'zt',
  'podman',
  'cni',
  'flannel',
  'kube',
  'lo',
];

bool _looksVirtualInterface(String name) {
  final lower = name.trim().toLowerCase();
  if (lower.isEmpty) return false;
  for (final hint in _virtualInterfaceHints) {
    if (lower == hint ||
        lower.startsWith(hint) ||
        lower.contains('($hint') ||
        lower.contains(' $hint')) {
      return true;
    }
  }
  return false;
}

/// 从 `(interfaceName, ipv4)` 候选列表中挑选最适合局域网访问的地址。
///
/// 优先级：物理网卡 192.168.x > 物理网卡 10.x > 物理网卡 172.16-31.x >
/// 物理网卡其它 IPv4 > 虚拟网卡私有 IPv4 > 任意其它 IPv4。
String? pickBestLanIpv4(Iterable<({String name, String ip})> candidates) {
  String? bestIp;
  var bestScore = -1;

  for (final item in candidates) {
    final ip = item.ip.trim();
    if (ip.isEmpty || ip.startsWith('127.') || ip.startsWith('169.254.')) {
      continue;
    }
    final virtual = _looksVirtualInterface(item.name);
    final privateTier = _privateIpv4Tier(ip);
    // 物理网卡基础分 100，虚拟网卡基础分 10；私有网段细分加权 30 / 20 / 10 / 0。
    final score = (virtual ? 10 : 100) + privateTier;
    if (score > bestScore) {
      bestScore = score;
      bestIp = ip;
    }
  }
  return bestIp;
}

int _privateIpv4Tier(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return 0;
  final a = int.tryParse(parts[0]);
  final b = int.tryParse(parts[1]);
  if (a == null || b == null) return 0;
  if (a == 192 && b == 168) return 30;
  if (a == 10) return 20;
  if (a == 172 && b >= 16 && b <= 31) return 10;
  return 0;
}

/// 响应式本机局域网 IPv4 地址。
///
/// 刷新期间保留旧值不置空，彻底消除 UI 中 `FutureBuilder` 导致的闪烁。
final ValueNotifier<String?> lanIpv4Notifier = ValueNotifier<String?>(null);

Future<String?>? _cachedLanIpFuture;
DateTime? _lastLanLookupAt;

const Duration _lanCacheTtl = Duration(seconds: 30);

/// 使局域网 IP 缓存失效并在后台静默刷新（保留旧值直到新结果返回）。
void invalidateLanIpCache() {
  _cachedLanIpFuture = null;
  _lastLanLookupAt = null;
  unawaited(localLanIpv4(forceRefresh: true));
}

/// 返回一个适合给同一局域网设备使用的本机 IPv4 地址，并同步更新 [lanIpv4Notifier]。
Future<String?> localLanIpv4({bool forceRefresh = false}) {
  final existing = _cachedLanIpFuture;
  final last = _lastLanLookupAt;
  if (!forceRefresh &&
      existing != null &&
      last != null &&
      DateTime.now().difference(last) < _lanCacheTtl) {
    return existing;
  }
  _lastLanLookupAt = DateTime.now();
  final future = _lookupLanIpv4().then((ip) {
    if (lanIpv4Notifier.value != ip) {
      lanIpv4Notifier.value = ip;
    }
    return ip;
  });
  _cachedLanIpFuture = future;
  return future;
}

Future<String?> _lookupLanIpv4() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    final candidates = <({String name, String ip})>[];
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        if (address.isLoopback || address.isLinkLocal) continue;
        candidates.add((name: interface.name, ip: address.address));
      }
    }
    return pickBestLanIpv4(candidates);
  } catch (_) {
    return null;
  }
}
