/// OAuth session (token pair + expiry) as returned by `/oauth/token`.
///
/// Pure Dart on purpose: no Flutter import, so `tool/` scripts can reuse it.
library;

class Session {
  Session({
    required this.accessToken,
    required this.refreshToken,
    required this.expiresAt,
  });

  final String accessToken;
  final String refreshToken;
  final DateTime expiresAt;

  bool get isExpired => DateTime.now().isAfter(expiresAt);

  factory Session.fromJson(Map<String, dynamic> json) => Session(
    accessToken: json['access_token'] as String,
    refreshToken: json['refresh_token'] as String? ?? '',
    expiresAt: DateTime.now().add(
      Duration(seconds: json['expires_in'] as int? ?? 0),
    ),
  );
}
