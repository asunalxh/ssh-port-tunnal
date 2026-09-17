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
    var a = address.replaceAll('[', '').replaceAll(']', '');
    // 去掉 IPv6 的 scope，例如 `fe80::1%eth0`。
    final scope = a.indexOf('%');
    if (scope != -1) a = a.substring(0, scope);
    if (a.isEmpty || a == '*' || a == '0.0.0.0' || a == '::') return '127.0.0.1';
    return a;
  }

  String get label => process == null || process!.isEmpty ? '端口 $port' : '$process · $port';

  Map<String, dynamic> toJson() => {
        'port': port,
        'address': address,
        if (process != null) 'process': process,
        'protocol': protocol,
      };

  factory RemotePort.fromJson(Map<String, dynamic> json) => RemotePort(
        port: json['port'] as int,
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
  });

  final int remotePort;
  bool enabled;

  /// 本地监听端口，null 表示与远端一致。
  int? localPort;
  String remoteHost;
  String? process;

  int get bindPort => localPort ?? remotePort;

  Map<String, dynamic> toJson() => {
        'remotePort': remotePort,
        if (localPort != null) 'localPort': localPort,
        'enabled': enabled,
      };

  factory PortRule.fromJson(Map<String, dynamic> json) => PortRule(
        remotePort: json['remotePort'] as int,
        enabled: json['enabled'] as bool? ?? true,
        localPort: json['localPort'] as int?,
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
        rules: rules
            .map((r) => PortRule(
                  remotePort: r.remotePort,
                  enabled: r.enabled,
                  localPort: r.localPort,
                ))
            .toList(),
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
        if (scanCommand != null && scanCommand!.isNotEmpty) 'scanCommand': scanCommand,
        'rules': rules.map((r) => r.toJson()).toList(),
      };

  factory SshProfile.fromJson(Map<String, dynamic> json) => SshProfile(
        id: json['id'] as String,
        name: json['name'] as String? ?? '',
        host: json['host'] as String? ?? '',
        port: json['port'] as int? ?? 22,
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
        rules: (json['rules'] as List<dynamic>? ?? [])
            .map((e) => PortRule.fromJson(e as Map<String, dynamic>))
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
