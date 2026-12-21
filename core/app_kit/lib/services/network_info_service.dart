import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

class LocalNetworkAddress {
  const LocalNetworkAddress({
    required this.interfaceName,
    required this.address,
    required this.type,
    required this.isLoopback,
  });

  final String interfaceName;
  final String address;
  final InternetAddressType type;
  final bool isLoopback;

  String get typeLabel => type == InternetAddressType.IPv6 ? 'IPv6' : 'IPv4';
}

class PublicIpInfo {
  const PublicIpInfo({
    required this.ip,
    this.location,
    this.isp,
    required this.source,
  });

  final String ip;
  final String? location;
  final String? isp;
  final String source;

  String get summary {
    final parts = [
      if (location != null && location!.isNotEmpty) location!,
      if (isp != null && isp!.isNotEmpty) isp!,
    ];
    return parts.join(' · ');
  }
}

class NetworkInfoException implements Exception {
  const NetworkInfoException(this.message);

  final String message;

  @override
  String toString() => message;
}

class NetworkInfoService {
  NetworkInfoService({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const Duration _timeout = Duration(seconds: 8);

  static const Map<String, String> _headers = {
    'Accept': 'application/json',
    'User-Agent': 'DoBuilder/1.0',
  };

  Future<List<LocalNetworkAddress>> loadLocalAddresses() async {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.any,
      includeLoopback: true,
      includeLinkLocal: false,
    );

    final results = <LocalNetworkAddress>[];
    for (final interface in interfaces) {
      for (final address in interface.addresses) {
        results.add(
          LocalNetworkAddress(
            interfaceName: interface.name,
            address: address.address,
            type: address.type,
            isLoopback: address.isLoopback,
          ),
        );
      }
    }

    results.sort((a, b) {
      if (a.isLoopback != b.isLoopback) {
        return a.isLoopback ? 1 : -1;
      }
      if (a.type != b.type) {
        return a.type == InternetAddressType.IPv4 ? -1 : 1;
      }
      return a.interfaceName.compareTo(b.interfaceName);
    });
    return results;
  }

  Future<PublicIpInfo> fetchPublicIp() async {
    final failures = <String>[];

    for (final endpoint in _endpoints) {
      try {
        final response = await _client
            .get(Uri.parse(endpoint.url), headers: _headers)
            .timeout(_timeout);
        if (response.statusCode != 200) {
          failures.add('${endpoint.name}：HTTP ${response.statusCode}');
          continue;
        }
        final decoded = jsonDecode(utf8.decode(response.bodyBytes));
        final info = endpoint.parse(decoded);
        if (info != null && info.ip.isNotEmpty) {
          return info;
        }
        failures.add('${endpoint.name}：返回数据无法识别');
      } catch (error) {
        failures.add('${endpoint.name}：$error');
      }
    }

    throw NetworkInfoException(
      failures.isEmpty
          ? '无法获取公网 IP，请检查网络连接'
          : '无法获取公网 IP（${failures.join('；')}）',
    );
  }

  void dispose() {
    _client.close();
  }

  static const List<_PublicEndpoint> _endpoints = [
    _PublicEndpoint(
      name: 'ipip.net',
      url: 'https://myip.ipip.net/json',
      parse: _parseIpip,
    ),
    _PublicEndpoint(
      name: 'ipwho.is',
      url: 'https://ipwho.is/',
      parse: _parseIpwhois,
    ),
    _PublicEndpoint(
      name: 'ipinfo.io',
      url: 'https://ipinfo.io/json',
      parse: _parseIpinfo,
    ),
  ];
}

class _PublicEndpoint {
  const _PublicEndpoint({
    required this.name,
    required this.url,
    required this.parse,
  });

  final String name;
  final String url;
  final PublicIpInfo? Function(Object? json) parse;
}

PublicIpInfo? _parseIpip(Object? json) {
  if (json is! Map<String, dynamic> || json['ret'] != 'ok') {
    return null;
  }
  final data = json['data'];
  if (data is! Map<String, dynamic>) {
    return null;
  }
  final ip = data['ip'];
  if (ip is! String || ip.isEmpty) {
    return null;
  }

  String? location;
  String? isp;
  final rawLocation = data['location'];
  if (rawLocation is List) {
    final parts = rawLocation
        .whereType<String>()
        .where((part) => part.trim().isNotEmpty)
        .toList();
    if (parts.isNotEmpty) {
      location = parts.take(3).join(' ');
    }
    if (parts.length > 3) {
      isp = parts.skip(3).first;
    }
  }

  return PublicIpInfo(
    ip: ip,
    location: location,
    isp: isp,
    source: 'myip.ipip.net',
  );
}

PublicIpInfo? _parseIpwhois(Object? json) {
  if (json is! Map<String, dynamic> || json['success'] != true) {
    return null;
  }
  final ip = json['ip'];
  if (ip is! String || ip.isEmpty) {
    return null;
  }

  final location = [
    json['country'],
    json['region'],
    json['city'],
  ].whereType<String>().where((part) => part.isNotEmpty).join(' ');

  final connection = json['connection'];
  String? isp;
  if (connection is Map<String, dynamic>) {
    final value = connection['isp'] ?? connection['org'];
    if (value is String && value.isNotEmpty) {
      isp = value;
    }
  }

  return PublicIpInfo(
    ip: ip,
    location: location.isEmpty ? null : location,
    isp: isp,
    source: 'ipwho.is',
  );
}

PublicIpInfo? _parseIpinfo(Object? json) {
  if (json is! Map<String, dynamic>) {
    return null;
  }
  final ip = json['ip'];
  if (ip is! String || ip.isEmpty) {
    return null;
  }

  final location = [
    json['country'],
    json['region'],
    json['city'],
  ].whereType<String>().where((part) => part.isNotEmpty).join(' ');

  final org = json['org'];
  return PublicIpInfo(
    ip: ip,
    location: location.isEmpty ? null : location,
    isp: org is String && org.isNotEmpty ? org : null,
    source: 'ipinfo.io',
  );
}
