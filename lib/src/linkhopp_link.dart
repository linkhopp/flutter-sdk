/// A resolved deep link.
class LinkHoppLink {
  /// The destination URL / deep link.
  final String destinationUrl;

  /// Free-form metadata.
  final Map<String, dynamic> metadata;

  /// Campaign name (if set).
  final String? campaign;

  /// UTM parameters.
  final String? utmSource;
  final String? utmMedium;
  final String? utmCampaign;

  /// How the match came about.
  final String? matchMethod;

  LinkHoppLink({
    required this.destinationUrl,
    this.metadata = const {},
    this.campaign,
    this.utmSource,
    this.utmMedium,
    this.utmCampaign,
    this.matchMethod,
  });

  factory LinkHoppLink.fromJson(Map<String, dynamic> json) {
    final link = json['link'] as Map<String, dynamic>? ?? json;
    return LinkHoppLink(
      destinationUrl: link['destination_url'] as String? ?? '',
      metadata: (link['metadata'] as Map<String, dynamic>?) ?? {},
      campaign: link['campaign'] as String?,
      utmSource: link['utm_source'] as String?,
      utmMedium: link['utm_medium'] as String?,
      utmCampaign: link['utm_campaign'] as String?,
      matchMethod: json['method'] as String?,
    );
  }

  /// Extracts the path from the destination URL,
  /// e.g. "myapp://product/123" → "/product/123",
  /// "https://example.com/a?b=1" → "/a?b=1"
  String get path {
    final uri = Uri.tryParse(destinationUrl);
    if (uri == null) return destinationUrl;
    var p = uri.path;
    final isWeb = uri.scheme == 'http' || uri.scheme == 'https';
    // Custom schemes: Dart reads "myapp://product/123" as host "product".
    // There, the host belongs to the path.
    if (!isWeb && uri.host.isNotEmpty) p = '/${uri.host}$p';
    return p + (uri.query.isNotEmpty ? '?${uri.query}' : '');
  }
}
