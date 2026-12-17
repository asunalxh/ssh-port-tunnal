import 'dart:convert';

enum AuthMode { password, key }

/// 被穿透端扫描到的一个监听端口。
class RemotePort {
  const RemotePort({
    required this.port,
    required this.address,
    this.process,
    this.protocol = 'tcp',
  });

  final int port;

  /// 服务端原始监听地址，可能是 `0.0.0.0` / `::` / `127.0.0.1` / `[::1]`。
  final String address;
  final String? process;
  final String protocol;

  /// 从服务端侧连接该端口时使用的地址。
  String get connectHost {
    var a = address.trim().replaceAll('[', '').replaceAll(']', '');
    // 去掉 IPv6 的 scope，例如 `fe80::1%eth0` 或 `127.0.0.53%lo`。
    final scope = a.indexOf('%');
    if (scope != -1) a = a.substring(0, scope);
    // IPv4-mapped IPv6，例如 `::ffff:127.0.0.1` 或 `::ffff:0.0.0.0`。
    if (a.toLowerCase().startsWith('::ffff:')) {
      a = a.substring(7);
    }
    if (a.isEmpty || a == '*' || a == '0.0.0.0' || a == '::') return '127.0.0.1';
    return a;
  }

  String get label =>
      process == null || process!.isEmpty ? '端口 $port' : '$process · $port';

  Map<String, dynamic> toJson() => {
        'port': port,
        'address': address,
        if (process != null) 'process': process,
        'protocol': protocol,
      };

  factory RemotePort.fromJson(Map<String, dynamic> json) => RemotePort(
        port: (json['port'] as num).toInt(),
        address: json['address'] as String? ?? '0.0.0.0',
        process: json['process'] as String?,
        protocol: json['protocol'] as String? ?? 'tcp',
      );
}

/// 用户对单个端口的转发策略（持久化保存）。
class PortRule {
  PortRule({
    required this.remotePort,
    this.enabled = true,
    this.localPort,
    this.remoteHost = '127.0.0.1',
    this.process,
    this.alias,
    this.pinned = false,
    this.manual = false,
  });

  final int remotePort;
  bool enabled;

  /// 本地监听端口，null 表示与远端一致。
  int? localPort;
  String remoteHost;
  String? process;

  /// 用户自定义的端口备注/别名（例如「管理后台」「PostgreSQL」）。
  String? alias;

  /// 是否置顶显示。
  bool pinned;

  /// 是否为手动添加的静态规则（扫描未发现时也不会自动移除）。
  bool manual;

  int get bindPort => localPort ?? remotePort;

  PortRule copy() => PortRule(
        remotePort: remotePort,
        enabled: enabled,
        localPort: localPort,
        remoteHost: remoteHost,
        process: process,
        alias: alias,
        pinned: pinned,
        manual: manual,
      );

  Map<String, dynamic> toJson() => {
        'remotePort': remotePort,
        if (localPort != null) 'localPort': localPort,
        'enabled': enabled,
        if (remoteHost.isNotEmpty && remoteHost != '127.0.0.1')
          'remoteHost': remoteHost,
        if (process != null && process!.isNotEmpty) 'process': process,
        if (alias != null && alias!.trim().isNotEmpty) 'alias': alias!.trim(),
        if (pinned) 'pinned': true,
        if (manual) 'manual': true,
      };

  factory PortRule.fromJson(Map<String, dynamic> json) => PortRule(
        remotePort: (json['remotePort'] as num).toInt(),
        enabled: json['enabled'] as bool? ?? true,
        localPort: (json['localPort'] as num?)?.toInt(),
        remoteHost: (json['remoteHost'] as String?)?.trim().isNotEmpty == true
            ? (json['remoteHost'] as String).trim()
            : '127.0.0.1',
        process: json['process'] as String?,
        alias: json['alias'] as String?,
        pinned: json['pinned'] as bool? ?? false,
        manual: json['manual'] as bool? ?? false,
      );
}

class SshProfile {
  SshProfile({
    required this.id,
    required this.name,
    required this.host,
    this.port = 22,
    required this.username,
    this.authMode = AuthMode.password,
    this.autoForward = true,
    this.autoConnect = false,
    this.autoReconnect = true,
    this.localBindAddress = '127.0.0.1',
    this.scanCommand,
    this.autoScanIntervalSeconds = 0,
    List<PortRule>? rules,
  }) : rules = rules ?? <PortRule>[];

  final String id;
  String name;
  String host;
  int port;
  String username;
  AuthMode authMode;

  /// 默认穿透扫描到的全部监听端口。
  bool autoForward;
  bool autoConnect;
  bool autoReconnect;

  /// 本地监听地址，默认仅本机可访问。
  String localBindAddress;

  /// 自定义扫描命令，留空则使用内置命令。
  String? scanCommand;

  /// 定时自动扫描端口的间隔（秒）；0 表示仅在连接成功与手动触发时扫描。
  int autoScanIntervalSeconds;

  final List<PortRule> rules;

  PortRule? ruleFor(int remotePort) {
    for (final r in rules) {
      if (r.remotePort == remotePort) return r;
    }
    return null;
  }

  PortRule ensureRule(int remotePort, {bool? defaultEnabled}) {
    final existing = ruleFor(remotePort);
    if (existing != null) return existing;
    final rule = PortRule(
      remotePort: remotePort,
      enabled: defaultEnabled ?? autoForward,
    );
    rules.add(rule);
    rules.sort((a, b) => a.remotePort.compareTo(b.remotePort));
    return rule;
  }

  bool removeRule(int remotePort) {
    final before = rules.length;
    rules.removeWhere((r) => r.remotePort == remotePort);
    return rules.length != before;
  }

  SshProfile copy() => SshProfile(
        id: id,
        name: name,
        host: host,
        port: port,
        username: username,
        authMode: authMode,
        autoForward: autoForward,
        autoConnect: autoConnect,
        autoReconnect: autoReconnect,
        localBindAddress: localBindAddress,
        scanCommand: scanCommand,
        autoScanIntervalSeconds: autoScanIntervalSeconds,
        rules: rules.map((r) => r.copy()).toList(),
      );

  SshProfile duplicateWithId(String newId) => SshProfile(
        id: newId,
        name: '$name 副本',
        host: host,
        port: port,
        username: username,
        authMode: authMode,
        autoForward: autoForward,
        autoConnect: false,
        autoReconnect: autoReconnect,
        localBindAddress: localBindAddress,
        scanCommand: scanCommand,
        autoScanIntervalSeconds: autoScanIntervalSeconds,
        rules: rules.map((r) => r.copy()).toList(),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'username': username,
        'authMode': authMode.name,
        'autoForward': autoForward,
        'autoConnect': autoConnect,
        'autoReconnect': autoReconnect,
        'localBindAddress': localBindAddress,
        if (scanCommand != null && scanCommand!.isNotEmpty)
          'scanCommand': scanCommand,
        if (autoScanIntervalSeconds > 0)
          'autoScanIntervalSeconds': autoScanIntervalSeconds,
        'rules': rules.map((r) => r.toJson()).toList(),
      };

  factory SshProfile.fromJson(Map<String, dynamic> json) => SshProfile(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        host: json['host'] as String? ?? '',
        port: (json['port'] as num?)?.toInt() ?? 22,
        username: json['username'] as String? ?? '',
        authMode: AuthMode.values.firstWhere(
          (m) => m.name == json['authMode'],
          orElse: () => AuthMode.password,
        ),
        autoForward: json['autoForward'] as bool? ?? true,
        autoConnect: json['autoConnect'] as bool? ?? false,
        autoReconnect: json['autoReconnect'] as bool? ?? true,
        localBindAddress: json['localBindAddress'] as String? ?? '127.0.0.1',
        scanCommand: json['scanCommand'] as String?,
        autoScanIntervalSeconds:
            (json['autoScanIntervalSeconds'] as num?)?.toInt() ?? 0,
        rules: (json['rules'] as List<dynamic>? ?? [])
            .map((e) => PortRule.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );

  String encode() => jsonEncode(toJson());

  static SshProfile decode(String source) =>
      SshProfile.fromJson(jsonDecode(source) as Map<String, dynamic>);
}

/// 私有凭据，存放于系统安全存储。
class SshSecrets {
  const SshSecrets({this.password, this.privateKey, this.passphrase});

  final String? password;
  final String? privateKey;
  final String? passphrase;

  bool get hasAnything =>
      (password?.isNotEmpty ?? false) || (privateKey?.isNotEmpty ?? false);

  Map<String, dynamic> toJson() => {
        if (password != null) 'password': password,
        if (privateKey != null) 'privateKey': privateKey,
        if (passphrase != null) 'passphrase': passphrase,
      };

  factory SshSecrets.fromJson(Map<String, dynamic> json) => SshSecrets(
        password: json['password'] as String?,
        privateKey: json['privateKey'] as String?,
        passphrase: json['passphrase'] as String?,
      );
}
