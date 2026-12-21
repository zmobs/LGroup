class PublicIpRecord {
  const PublicIpRecord({
    required this.id,
    required this.ip,
    required this.source,
    required this.recordedAt,
    this.location,
    this.isp,
  });

  final int id;
  final String ip;
  final String? location;
  final String? isp;
  final String source;
  final DateTime recordedAt;

  String get summary {
    final parts = [
      if (location != null && location!.isNotEmpty) location!,
      if (isp != null && isp!.isNotEmpty) isp!,
    ];
    return parts.join(' · ');
  }

  factory PublicIpRecord.fromMap(Map<String, Object?> map) {
    return PublicIpRecord(
      id: map['id'] as int? ?? 0,
      ip: map['ip'] as String? ?? '',
      location: map['location'] as String?,
      isp: map['isp'] as String?,
      source: map['source'] as String? ?? '',
      recordedAt: DateTime.fromMillisecondsSinceEpoch(
        map['recorded_at'] as int? ?? 0,
      ),
    );
  }
}
