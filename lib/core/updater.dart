import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../version.dart';

/// 「检查更新」相关的错误，消息可直接展示给用户。
class UpdaterException implements Exception {
  const UpdaterException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// GitHub Release 里的一个附件。
class ReleaseAsset {
  ReleaseAsset({
    required this.name,
    required this.browserUrl,
    required this.apiUrl,
    required this.size,
  });

  final String name;
  final String browserUrl;
  final String apiUrl;
  final int size;
}

/// 最新版本信息。
class UpdateInfo {
  UpdateInfo({
    required this.tag,
    required this.version,
    required this.notes,
    required this.assets,
  });

  final String tag;

  /// 去掉前缀 `v` 的版本号，例如 `1.3.1`。
  final String version;
  final String notes;
  final List<ReleaseAsset> assets;
}

/// 从 GitHub Releases 拉取最新版本、下载安装包并启动安装。
class Updater {
  Updater({
    this.repository = kUpdateRepository,
    this.token,
  });

  final String repository;

  /// 私有仓库需要的 token（可选）。为空时按公开仓库匿名访问。
  final String? token;

  static const String _apiBase = 'https://api.github.com';

  String get _userAgent => 'ssh-tunnal/$kAppVersion';

  String get _trimmedToken => token?.trim() ?? '';
  bool get _hasToken => _trimmedToken.isNotEmpty;

  /// 查询最新 release。仓库没有已发布版本时返回 null。
  Future<UpdateInfo?> check() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.getUrl(
        Uri.parse('$_apiBase/repos/$repository/releases/latest'),
      );
      request.headers
        ..set(HttpHeaders.userAgentHeader, _userAgent)
        ..set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      _authorize(request);

      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );

      if (response.statusCode == HttpStatus.notFound) {
        await response.drain<void>();
        throw const UpdaterException(
          '没有取到 Release：仓库可能是私有的（需在下方填入 GitHub Token），'
          '或还没有发布过版本。',
        );
      }
      if (response.statusCode == HttpStatus.forbidden) {
        await response.drain<void>();
        throw const UpdaterException(
          'GitHub 拒绝了请求（403）：可能是访问频率受限，或 Token 权限不足。',
        );
      }
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw UpdaterException('GitHub 返回 HTTP ${response.statusCode}');
      }

      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 20));
      final map = jsonDecode(body) as Map<String, dynamic>;
      final tag = (map['tag_name'] as String? ?? '').trim();
      final version = tag.startsWith('v') ? tag.substring(1) : tag;

      final assets = <ReleaseAsset>[];
      for (final raw in (map['assets'] as List<dynamic>? ?? const [])) {
        if (raw is! Map<String, dynamic>) continue;
        assets.add(
          ReleaseAsset(
            name: raw['name'] as String? ?? '',
            browserUrl: raw['browser_download_url'] as String? ?? '',
            apiUrl: raw['url'] as String? ?? '',
            size: (raw['size'] as num?)?.toInt() ?? 0,
          ),
        );
      }

      return UpdateInfo(
        tag: tag,
        version: version,
        notes: (map['body'] as String? ?? '').trim(),
        assets: assets,
      );
    } on TimeoutException {
      throw const UpdaterException('连接 GitHub 超时，请检查网络或代理设置。');
    } finally {
      client.close(force: true);
    }
  }

  /// 最新版本是否比当前版本新。
  bool isNewer(String version) => _compare(version, kAppVersion) > 0;

  /// 按当前平台挑选要下载的安装包。
  ReleaseAsset? pickAsset(UpdateInfo info) {
    Iterable<ReleaseAsset> candidates;
    if (Platform.isWindows) {
      candidates = info.assets.where(
        (a) => a.name.toLowerCase().endsWith('.exe'),
      );
    } else if (Platform.isMacOS) {
      candidates = info.assets.where(
        (a) => a.name.toLowerCase().endsWith('.dmg'),
      );
    } else if (Platform.isLinux) {
      candidates = info.assets.where((a) {
        final lower = a.name.toLowerCase();
        return lower.endsWith('.appimage') ||
            lower.endsWith('.deb') ||
            lower.endsWith('.tar.gz');
      });
    } else {
      return null;
    }
    final list = candidates.toList();
    if (list.isEmpty) return null;
    // 优先安装包（setup），其次第一个。
    return list.firstWhere(
      (a) => a.name.toLowerCase().contains('setup'),
      orElse: () => list.first,
    );
  }

  /// 下载附件到临时目录，返回本地文件。
  Future<File> download(
    ReleaseAsset asset, {
    void Function(int received, int total)? onProgress,
  }) async {
    final dir = await Directory.systemTemp.createTemp('ssh-tunnal-update');
    final file = File('${dir.path}${Platform.pathSeparator}${asset.name}');

    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    var completed = false;
    try {
      var uri = Uri.parse(
        asset.apiUrl.isNotEmpty ? asset.apiUrl : asset.browserUrl,
      );
      var withAuth = _hasToken;

      HttpClientResponse response;
      for (var hop = 0;; hop++) {
        final request = await client.getUrl(uri);
        request.headers
          ..set(HttpHeaders.userAgentHeader, _userAgent)
          ..set(HttpHeaders.acceptHeader, 'application/octet-stream');
        if (withAuth) {
          request.headers.set(
            HttpHeaders.authorizationHeader,
            'Bearer $_trimmedToken',
          );
        }
        response = await request.close().timeout(const Duration(seconds: 30));

        final location = response.headers.value(HttpHeaders.locationHeader);
        if (response.isRedirect && hop < 5 && location != null) {
          await response.drain<void>();
          uri = Uri.parse(location);
          // 跳转后的签名 URL 不能再携带 Authorization，否则会被拒绝。
          withAuth = false;
          continue;
        }
        break;
      }

      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        throw UpdaterException('下载失败：HTTP ${response.statusCode}');
      }

      final total =
          response.contentLength > 0 ? response.contentLength : asset.size;
      final sink = file.openWrite();
      var received = 0;
      try {
        await for (final chunk
            in response.timeout(const Duration(seconds: 30))) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      completed = true;
    } on TimeoutException {
      throw const UpdaterException('下载超时，请稍后重试。');
    } finally {
      client.close(force: true);
      if (!completed) {
        try {
          await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
    return file;
  }

  /// 启动已下载的安装包。
  Future<void> launchInstaller(File file) async {
    if (Platform.isWindows) {
      await Process.start(
        file.path,
        const [],
        mode: ProcessStartMode.detached,
      );
    } else if (Platform.isMacOS) {
      await Process.start('open', <String>[file.path]);
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', <String>[file.parent.path]);
    } else {
      throw const UpdaterException('当前平台不支持自动安装，请手动打开下载的文件');
    }
  }

  void _authorize(HttpClientRequest request) {
    if (_hasToken) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $_trimmedToken',
      );
    }
  }

  static int _compare(String a, String b) {
    List<int> parts(String v) => v
        .split(RegExp(r'[.+\-]'))
        .where((s) => s.isNotEmpty)
        .map((s) => int.tryParse(s) ?? 0)
        .toList();
    final x = parts(a);
    final y = parts(b);
    final n = x.length > y.length ? x.length : y.length;
    for (var i = 0; i < n; i++) {
      final xi = i < x.length ? x[i] : 0;
      final yi = i < y.length ? y[i] : 0;
      if (xi != yi) return xi.compareTo(yi);
    }
    return 0;
  }
}
