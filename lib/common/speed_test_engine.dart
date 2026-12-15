import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';

class _Endpoints {
  final Uri latencyUrl;
  final Uri downloadUrl;
  final Uri uploadUrl;
  final SpeedTestServer server;

  const _Endpoints({
    required this.latencyUrl,
    required this.downloadUrl,
    required this.uploadUrl,
    required this.server,
  });
}

class SpeedTestEngine {
  static const _connectTimeout = Duration(seconds: 10);
  static const _uploadChunkSize = 256 * 1024;
  static final Uint8List _uploadPayload = Uint8List(_uploadChunkSize);

  bool _cancelled = false;
  final Set<HttpClient> _clients = {};

  void cancel() {
    _cancelled = true;
    for (final client in _clients.toList()) {
      client.close(force: true);
    }
    _clients.clear();
  }

  HttpClient _createClient({required bool direct, int? mixedPort}) {
    final client = HttpClient()
      ..connectionTimeout = _connectTimeout
      ..autoUncompress = false
      ..maxConnectionsPerHost = 16;
    if (!direct && mixedPort != null && mixedPort > 0) {
      client.findProxy = (_) => 'PROXY $localhost:$mixedPort';
    } else {
      client.findProxy = (_) => 'DIRECT';
    }
    _clients.add(client);
    return client;
  }

  void _disposeClient(HttpClient client) {
    _clients.remove(client);
    client.close(force: true);
  }

  Future<List<SpeedTestNode>> fetchServers({
    required bool direct,
    int? mixedPort,
  }) async {
    final client = _createClient(direct: direct, mixedPort: mixedPort);
    try {
      final uri = Uri.parse(
        'https://www.speedtest.net/api/js/servers?engine=js&https_functional=true&limit=15',
      );
      final req = await client.getUrl(uri).timeout(_connectTimeout);
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(_connectTimeout);
      if (resp.statusCode != 200) return const [];
      final body = await resp.transform(utf8.decoder).join().timeout(_connectTimeout);
      final list = jsonDecode(body);
      if (list is! List) return const [];
      return [
        for (final item in list)
          if (item is Map)
            SpeedTestNode(
              host: '${item['host'] ?? ''}',
              name: '${item['name'] ?? ''}',
              cc: '${item['cc'] ?? ''}',
              sponsor: '${item['sponsor'] ?? ''}',
            ),
      ];
    } catch (_) {
      return const [];
    } finally {
      _disposeClient(client);
    }
  }

  Future<SpeedTestState> probe({
    required SpeedTestSettings settings,
    required bool direct,
    int? mixedPort,
  }) async {
    _cancelled = false;
    final client = _createClient(direct: direct, mixedPort: mixedPort);
    try {
      final trace = await _fetchCloudflareTrace(client);
      final endpoints = await _resolveEndpoints(
        client,
        settings,
        direct: direct,
        mixedPort: mixedPort,
      );
      return SpeedTestState(
        provider: settings.provider,
        protocol: SpeedTestProtocol.http1.value,
        streams: settings.multiThread
            ? SpeedTestSettingsExt.multiThreadStreams
            : 1,
        duration: settings.duration,
        direct: direct,
        exitIp: trace['ip'] ?? '',
        exitInfo: trace['loc'] != null
            ? <String, dynamic>{'countryCode': trace['loc']}
            : null,
        server: endpoints.server,
        phase: SpeedTestPhase.done,
      );
    } catch (_) {
      return SpeedTestState(
        provider: settings.provider,
        protocol: SpeedTestProtocol.http1.value,
        direct: direct,
        phase: SpeedTestPhase.done,
      );
    } finally {
      _disposeClient(client);
    }
  }

  Future<SpeedTestState> run({
    required SpeedTestSettings settings,
    required bool direct,
    int? mixedPort,
    required void Function(SpeedTestState state) onProgress,
  }) async {
    _cancelled = false;
    final streams = settings.multiThread
        ? SpeedTestSettingsExt.multiThreadStreams
        : 1;
    final durationSec = settings.duration.clamp(3, 30);
    final client = _createClient(direct: direct, mixedPort: mixedPort);

    var state = SpeedTestState(
      provider: settings.provider,
      protocol: SpeedTestProtocol.http1.value,
      streams: streams,
      duration: durationSec,
      direct: direct,
      phase: SpeedTestPhase.connecting,
    );
    onProgress(state);

    try {
      final trace = await _fetchCloudflareTrace(client);
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }
      final endpoints = await _resolveEndpoints(
        client,
        settings,
        direct: direct,
        mixedPort: mixedPort,
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      state = state.copyWith(
        exitIp: trace['ip'] ?? '',
        exitInfo: trace['loc'] != null
            ? <String, dynamic>{'countryCode': trace['loc']}
            : null,
        server: endpoints.server,
        phase: SpeedTestPhase.latency,
        progress: 0.05,
      );
      onProgress(state);

      final (latencyMs, jitterMs) = await _measureLatency(
        client,
        endpoints.latencyUrl,
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      state = state.copyWith(
        latency: latencyMs,
        jitter: jitterMs,
        phase: SpeedTestPhase.download,
        progress: 0.1,
      );
      onProgress(state);

      final downloadRes = await _measureDownload(
        client: client,
        url: endpoints.downloadUrl,
        streams: streams,
        duration: Duration(seconds: durationSec),
        onSample: (bps, fraction, totalBytes) {
          if (_cancelled) return;
          state = state.copyWith(
            phase: SpeedTestPhase.download,
            speed: bps,
            download: bps,
            bytes: totalBytes,
            progress: 0.1 + 0.45 * fraction,
          );
          onProgress(state);
        },
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      state = state.copyWith(
        download: downloadRes.bps,
        speed: 0,
        bytes: downloadRes.bytes,
        phase: SpeedTestPhase.upload,
        progress: 0.55,
      );
      onProgress(state);

      final uploadRes = await _measureUpload(
        client: client,
        url: endpoints.uploadUrl,
        streams: streams,
        duration: Duration(seconds: durationSec),
        baseBytes: downloadRes.bytes,
        onSample: (bps, fraction, totalBytes) {
          if (_cancelled) return;
          state = state.copyWith(
            phase: SpeedTestPhase.upload,
            speed: bps,
            upload: bps,
            bytes: totalBytes,
            progress: 0.55 + 0.45 * fraction,
          );
          onProgress(state);
        },
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      final finalState = state.copyWith(
        phase: SpeedTestPhase.done,
        progress: 1.0,
        speed: 0,
        download: downloadRes.bps,
        upload: uploadRes.bps,
        bytes: uploadRes.bytes,
        error: downloadRes.bps <= 0 && uploadRes.bps <= 0 ? 'unavailable' : '',
      );
      onProgress(finalState);
      return finalState;
    } on TimeoutException {
      return state.copyWith(phase: SpeedTestPhase.done, error: 'timeout');
    } catch (error) {
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }
      return state.copyWith(
        phase: SpeedTestPhase.done,
        error: error.toString(),
      );
    } finally {
      _disposeClient(client);
    }
  }

  Future<Map<String, String>> _fetchCloudflareTrace(HttpClient client) async {
    try {
      final req = await client
          .getUrl(Uri.parse('https://www.cloudflare.com/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp.transform(utf8.decoder).join().timeout(
        const Duration(seconds: 5),
      );
      final map = <String, String>{};
      for (final line in body.split('\n')) {
        final idx = line.indexOf('=');
        if (idx > 0) {
          map[line.substring(0, idx).trim()] = line.substring(idx + 1).trim();
        }
      }
      return map;
    } catch (_) {
      return const {};
    }
  }

  Future<_Endpoints> _resolveEndpoints(
    HttpClient client,
    SpeedTestSettings settings, {
    required bool direct,
    int? mixedPort,
  }) async {
    switch (settings.provider) {
      case SpeedTestProvider.apple:
        try {
          final req = await client
              .getUrl(Uri.parse('https://mensura.cdn-apple.com/api/v1/gm/config'))
              .timeout(_connectTimeout);
          req.headers.set(HttpHeaders.userAgentHeader, browserUa);
          final resp = await req.close().timeout(_connectTimeout);
          final body = await resp.transform(utf8.decoder).join().timeout(_connectTimeout);
          final json = jsonDecode(body) as Map<String, dynamic>;
          final urls = (json['urls'] as Map<String, dynamic>?) ?? const {};
          final small = '${urls['small_https_download_url'] ?? 'https://mensura.cdn-apple.com/api/v1/gm/small'}';
          final large = '${urls['large_https_download_url'] ?? 'https://mensura.cdn-apple.com/api/v1/gm/large'}';
          final upload = '${urls['https_upload_url'] ?? 'https://mensura.cdn-apple.com/api/v1/gm/slurp'}';
          return _Endpoints(
            latencyUrl: Uri.parse(small),
            downloadUrl: Uri.parse(large),
            uploadUrl: Uri.parse(upload),
            server: SpeedTestServer(
              host: Uri.parse(large).host,
              sponsor: 'Apple',
            ),
          );
        } catch (_) {
          return _Endpoints(
            latencyUrl: Uri.parse('https://mensura.cdn-apple.com/api/v1/gm/small'),
            downloadUrl: Uri.parse('https://mensura.cdn-apple.com/api/v1/gm/large'),
            uploadUrl: Uri.parse('https://mensura.cdn-apple.com/api/v1/gm/slurp'),
            server: const SpeedTestServer(
              host: 'mensura.cdn-apple.com',
              sponsor: 'Apple',
            ),
          );
        }

      case SpeedTestProvider.cloudflare:
        return _Endpoints(
          latencyUrl: Uri.parse('https://speed.cloudflare.com/__down?bytes=0'),
          downloadUrl: Uri.parse(
            'https://speed.cloudflare.com/__down?bytes=50000000',
          ),
          uploadUrl: Uri.parse('https://speed.cloudflare.com/__up'),
          server: const SpeedTestServer(
            host: 'speed.cloudflare.com',
            sponsor: 'Cloudflare',
          ),
        );

      case SpeedTestProvider.speedtest:
        SpeedTestNode? node = settings.server;
        if (node == null || node.host.isEmpty) {
          final servers = await fetchServers(
            direct: direct,
            mixedPort: mixedPort,
          );
          if (servers.isNotEmpty) {
            node = servers.first;
          }
        }
        if (node != null && node.host.isNotEmpty) {
          final host = node.host;
          return _Endpoints(
            latencyUrl: Uri.parse('https://$host/hello'),
            downloadUrl: Uri.parse('https://$host/download?size=25000000'),
            uploadUrl: Uri.parse('https://$host/upload'),
            server: SpeedTestServer(
              host: host,
              city: node.name,
              country: node.cc,
              sponsor: node.sponsor,
            ),
          );
        }
        return _Endpoints(
          latencyUrl: Uri.parse('https://speed.cloudflare.com/__down?bytes=0'),
          downloadUrl: Uri.parse(
            'https://speed.cloudflare.com/__down?bytes=50000000',
          ),
          uploadUrl: Uri.parse('https://speed.cloudflare.com/__up'),
          server: const SpeedTestServer(
            host: 'speed.cloudflare.com',
            sponsor: 'Speedtest.net',
          ),
        );
    }
  }

  Future<(double, double)> _measureLatency(
    HttpClient client,
    Uri url,
  ) async {
    final samples = <double>[];
    for (var i = 0; i < 5; i++) {
      if (_cancelled) break;
      final sw = Stopwatch()..start();
      try {
        final req = await client.getUrl(url).timeout(const Duration(seconds: 5));
        req.headers.set(HttpHeaders.userAgentHeader, browserUa);
        final resp = await req.close().timeout(const Duration(seconds: 5));
        sw.stop();
        await resp.drain<void>().timeout(
          const Duration(seconds: 2),
          onTimeout: () {},
        );
        if (i > 0 || samples.isEmpty) {
          samples.add(sw.elapsedMicroseconds / 1000.0);
        }
      } catch (_) {
        // Ignore individual probe glitches.
      }
    }
    if (samples.isEmpty) return (0.0, 0.0);
    samples.sort();
    final median = samples[samples.length ~/ 2];
    if (samples.length < 2) return (median, 0.0);
    var diffSum = 0.0;
    for (var i = 1; i < samples.length; i++) {
      diffSum += (samples[i] - samples[i - 1]).abs();
    }
    return (median, diffSum / (samples.length - 1));
  }

  Future<({double bps, int bytes})> _measureDownload({
    required HttpClient client,
    required Uri url,
    required int streams,
    required Duration duration,
    required void Function(double bps, double fraction, int totalBytes) onSample,
  }) async {
    final sw = Stopwatch()..start();
    final deadline = DateTime.now().add(duration);
    var totalBytes = 0;
    var lastBytes = 0;
    var lastUs = 0;
    var stopWorkers = false;

    final ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled || stopWorkers) return;
      final nowUs = sw.elapsedMicroseconds;
      final deltaUs = nowUs - lastUs;
      final deltaBytes = totalBytes - lastBytes;
      if (deltaUs > 0) {
        final instantBps = (deltaBytes * 8.0) / (deltaUs / 1e6);
        final fraction = (sw.elapsedMilliseconds / duration.inMilliseconds)
            .clamp(0.0, 1.0);
        onSample(instantBps, fraction, totalBytes);
      }
      lastBytes = totalBytes;
      lastUs = nowUs;
    });

    Future<void> worker() async {
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        try {
          final req = await client.getUrl(url).timeout(_connectTimeout);
          req.headers.set(HttpHeaders.userAgentHeader, browserUa);
          final resp = await req.close().timeout(_connectTimeout);
          await for (final chunk in resp) {
            totalBytes += chunk.length;
            if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
              break;
            }
          }
        } catch (_) {
          if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
    }

    try {
      await Future.wait(
        List.generate(math.max(1, streams), (_) => worker()),
      ).timeout(
        duration + const Duration(seconds: 2),
        onTimeout: () {
          stopWorkers = true;
          return const [];
        },
      );
    } finally {
      stopWorkers = true;
      ticker.cancel();
      sw.stop();
    }

    final elapsedSec = sw.elapsedMicroseconds / 1e6;
    final avgBps = elapsedSec > 0 ? (totalBytes * 8.0) / elapsedSec : 0.0;
    return (bps: avgBps, bytes: totalBytes);
  }

  Future<({double bps, int bytes})> _measureUpload({
    required HttpClient client,
    required Uri url,
    required int streams,
    required Duration duration,
    required int baseBytes,
    required void Function(double bps, double fraction, int totalBytes) onSample,
  }) async {
    final sw = Stopwatch()..start();
    final deadline = DateTime.now().add(duration);
    var uploadedBytes = 0;
    var lastBytes = 0;
    var lastUs = 0;
    var stopWorkers = false;

    final ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled || stopWorkers) return;
      final nowUs = sw.elapsedMicroseconds;
      final deltaUs = nowUs - lastUs;
      final deltaBytes = uploadedBytes - lastBytes;
      if (deltaUs > 0) {
        final instantBps = (deltaBytes * 8.0) / (deltaUs / 1e6);
        final fraction = (sw.elapsedMilliseconds / duration.inMilliseconds)
            .clamp(0.0, 1.0);
        onSample(instantBps, fraction, baseBytes + uploadedBytes);
      }
      lastBytes = uploadedBytes;
      lastUs = nowUs;
    });

    Future<void> worker() async {
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        try {
          final req = await client.postUrl(url).timeout(_connectTimeout);
          req.headers.set(HttpHeaders.userAgentHeader, browserUa);
          req.headers.contentType = ContentType.binary;
          req.contentLength = _uploadChunkSize * 4;
          for (var i = 0; i < 4; i++) {
            if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
              break;
            }
            req.add(_uploadPayload);
            await req.flush();
            uploadedBytes += _uploadPayload.length;
          }
          final resp = await req.close().timeout(const Duration(seconds: 5));
          await resp.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
        } catch (_) {
          if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
    }

    try {
      await Future.wait(
        List.generate(math.max(1, streams), (_) => worker()),
      ).timeout(
        duration + const Duration(seconds: 2),
        onTimeout: () {
          stopWorkers = true;
          return const [];
        },
      );
    } finally {
      stopWorkers = true;
      ticker.cancel();
      sw.stop();
    }

    final elapsedSec = sw.elapsedMicroseconds / 1e6;
    final avgBps = elapsedSec > 0 ? (uploadedBytes * 8.0) / elapsedSec : 0.0;
    return (bps: avgBps, bytes: baseBytes + uploadedBytes);
  }
}
