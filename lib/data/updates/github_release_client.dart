import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'package:spigaa/core/update_config.dart';
import 'package:spigaa/data/logging.dart';
import 'package:spigaa/data/updates/update_manifest.dart';
import 'package:spigaa/data/updates/update_service.dart';

class UpdateCheckResult {
  const UpdateCheckResult({
    this.manifest,
    this.etag,
    required this.notModified,
  });

  final UpdateManifest? manifest;
  final String? etag;
  final bool notModified;
}

class GithubReleaseClient {
  GithubReleaseClient({required this.manifestUrl, http.Client? client})
    : _client = client ?? http.Client();

  final Uri manifestUrl;
  final http.Client _client;

  Future<UpdateCheckResult> fetchManifest({
    String? etag,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    appLog('GithubReleaseClient.fetchManifest: url=$manifestUrl, etag=$etag');
    try {
      final response = await _client
          .get(
            manifestUrl,
            headers: {
              'Accept': 'application/json',
              'User-Agent': 'SPIGAA-Updater',
              if (etag != null && etag.isNotEmpty) 'If-None-Match': etag,
            },
          )
          .timeout(timeout);

      if (response.statusCode == 304) {
        appLog('GithubReleaseClient.fetchManifest: 304 not modified');
        return UpdateCheckResult(
          etag: response.headers['etag'] ?? etag,
          notModified: true,
        );
      }
      appLog(
        'GithubReleaseClient.fetchManifest: status=${response.statusCode}, contentLength=${response.contentLength}',
      );
      if (response.statusCode != 200) {
        throw UpdateCheckException(
          'Manifest request failed: ${response.statusCode}',
          statusCode: response.statusCode,
        );
      }

      // Follow-up requests must stay on GitHub's release infrastructure.
      // A redirect to an arbitrary host must not be accepted silently.
      final finalUri = response.request?.url;
      if (finalUri != null) {
        final host = finalUri.host.toLowerCase();
        final allowed =
            host == 'github.com' ||
            host == 'objects.githubusercontent.com' ||
            host == 'github-releases.githubusercontent.com' ||
            host.endsWith('.githubusercontent.com') ||
            UpdateConfig.isLocalTestHost(host);
        if (!allowed) {
          throw UpdateCheckException(
            'Manifest redirect host is not allowed: $host',
            statusCode: response.statusCode,
          );
        }
      }

      appLog(
        'GithubReleaseClient.fetchManifest: body length=${response.body.length}',
      );
      final decoded = jsonDecode(response.body);
      if (decoded is! Map) {
        throw const FormatException('Update manifest must be a JSON object.');
      }
      appLog('GithubReleaseClient.fetchManifest: parsing manifest');
      final manifest = UpdateManifest.fromJson(decoded.cast<String, Object?>());
      appLog(
        'GithubReleaseClient.fetchManifest: parsed manifest versionCode=${manifest.versionCode}',
      );
      appLog('GithubReleaseClient.fetchManifest: returning UpdateCheckResult');
      return UpdateCheckResult(
        manifest: manifest,
        etag: response.headers['etag'],
        notModified: false,
      );
    } on UpdateCheckException catch (e, st) {
      appLog(
        'GithubReleaseClient.fetchManifest: UpdateCheckException $e, stack=$st',
      );
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on TimeoutException catch (e, st) {
      appLog(
        'GithubReleaseClient.fetchManifest: TimeoutException $e, stack=$st',
      );
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on SocketException catch (e, st) {
      appLog(
        'GithubReleaseClient.fetchManifest: SocketException $e, stack=$st',
      );
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on http.ClientException catch (e, st) {
      appLog(
        'GithubReleaseClient.fetchManifest: ClientException $e, stack=$st',
      );
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    } on Exception catch (e, st) {
      appLog('GithubReleaseClient.fetchManifest: Exception $e, stack=$st');
      throw UpdateServiceException(UpdateServiceError.network, '$e');
    }
  }
}

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}
