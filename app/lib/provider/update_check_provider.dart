import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/changelog.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('UpdateCheck');

const _latestReleaseApiUrl = 'https://api.github.com/repos/Domino510/localsend-auto-open/releases/latest';
const _repoUrlPrefix = 'https://github.com/Domino510/localsend-auto-open/';
const _defaultReleasesUrl = '${_repoUrlPrefix}releases/latest';
const _checkInterval = Duration(hours: 24);
final _versionPattern = RegExp(r'^v?(\d+(?:\.\d+)+)');

class UpdateInfo {
  final String version;
  final String url;

  const UpdateInfo({
    required this.version,
    required this.url,
  });
}

/// Newer release published in the custom GitHub repository, announced by a banner in the receive tab.
final updateBannerProvider = StateProvider<UpdateInfo?>((ref) => null, debugLabel: 'updateBannerProvider');

Future<void> checkForAppUpdate(Ref ref, {required String currentVersion}) async {
  if (!checkPlatformIsDesktop()) {
    return;
  }

  final persistence = ref.read(persistenceProvider);
  final ignoredVersion = persistence.getIgnoredUpdateVersion();
  final cachedVersion = persistence.getAvailableUpdateVersion();
  final cachedUrl = persistence.getAvailableUpdateUrl();

  if (cachedVersion != null) {
    if (isNewerVersion(cachedVersion, currentVersion)) {
      if (cachedVersion != ignoredVersion) {
        ref
            .notifier(updateBannerProvider)
            .setState(
              (_) => UpdateInfo(
                version: cachedVersion,
                url: _sanitizeReleaseUrl(cachedUrl),
              ),
            );
      }
    } else {
      await persistence.setAvailableUpdateVersion(null);
      await persistence.setAvailableUpdateUrl(null);
      ref.notifier(updateBannerProvider).setState((_) => null);
    }
  }

  final nowMs = DateTime.now().millisecondsSinceEpoch;
  final lastCheckMs = persistence.getLastUpdateCheckMs();
  if (lastCheckMs != null && nowMs - lastCheckMs < _checkInterval.inMilliseconds) {
    return;
  }

  await persistence.setLastUpdateCheckMs(nowMs);

  final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
  try {
    final request = await client.getUrl(Uri.parse(_latestReleaseApiUrl)).timeout(const Duration(seconds: 6));
    request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
    request.headers.set(HttpHeaders.userAgentHeader, 'LocalSend/$currentVersion');

    final response = await request.close().timeout(const Duration(seconds: 6));
    if (response.statusCode != HttpStatus.ok) {
      _logger.fine('Update check returned HTTP ${response.statusCode}');
      return;
    }

    final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 6));
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      return;
    }

    final tagName = decoded['tag_name'] as String?;
    final match = tagName == null ? null : _versionPattern.firstMatch(tagName.trim());
    final remoteVersion = match?.group(1);
    if (remoteVersion == null) {
      return;
    }

    if (isNewerVersion(remoteVersion, currentVersion)) {
      final targetUrl = _sanitizeReleaseUrl(decoded['html_url'] as String?);
      await persistence.setAvailableUpdateVersion(remoteVersion);
      await persistence.setAvailableUpdateUrl(targetUrl);
      if (remoteVersion != persistence.getIgnoredUpdateVersion()) {
        ref
            .notifier(updateBannerProvider)
            .setState(
              (_) => UpdateInfo(
                version: remoteVersion,
                url: targetUrl,
              ),
            );
      }
    } else {
      await persistence.setAvailableUpdateVersion(null);
      await persistence.setAvailableUpdateUrl(null);
      ref.notifier(updateBannerProvider).setState((_) => null);
    }
  } catch (e) {
    _logger.fine('Update check failed', e);
  } finally {
    client.close(force: true);
  }
}

Future<void> dismissAppUpdate(Ref ref, String version) async {
  await ref.read(persistenceProvider).setIgnoredUpdateVersion(version);
  ref.notifier(updateBannerProvider).setState((_) => null);
}

String _sanitizeReleaseUrl(String? rawUrl) {
  if (rawUrl != null && rawUrl.startsWith(_repoUrlPrefix)) {
    return rawUrl;
  }
  return _defaultReleasesUrl;
}
