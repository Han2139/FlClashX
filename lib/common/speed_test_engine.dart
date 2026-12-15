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

  HttpClient _createClient({
    required bool direct,
    int? mixedPort,
    bool autoUncompress = false,
  }) {
    final client = HttpClient()
      ..connectionTimeout = _connectTimeout
      ..autoUncompress = autoUncompress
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
    final client = _createClient(
      direct: direct,
      mixedPort: mixedPort,
      autoUncompress: true,
    );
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
    SpeedTestOutbound? Function(String host)? resolveOutbound,
  }) async {
    _cancelled = false;
    final metaClient = _createClient(
      direct: direct,
      mixedPort: mixedPort,
      autoUncompress: true,
    );
    try {
      final exitData = await _fetchExitInfo(metaClient);
      final endpoints = await _resolveEndpoints(
        metaClient,
        settings,
        direct: direct,
        mixedPort: mixedPort,
        colo: exitData.colo,
      );
      var outbound = resolveOutbound?.call(endpoints.server.host);
      if (!direct && outbound == null && resolveOutbound != null) {
        await _touchEndpoint(metaClient, endpoints.latencyUrl);
        await Future<void>.delayed(const Duration(milliseconds: 180));
        outbound = resolveOutbound(endpoints.server.host);
      }
      return SpeedTestState(
        provider: settings.provider,
        protocol: SpeedTestProtocol.http1.value,
        streams: settings.multiThread
            ? SpeedTestSettingsExt.multiThreadStreams
            : 1,
        duration: settings.duration,
        direct: direct,
        exitIp: exitData.ip,
        exitInfo: exitData.info,
        outbound: outbound,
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
      _disposeClient(metaClient);
    }
  }

  Future<SpeedTestState> run({
    required SpeedTestSettings settings,
    required bool direct,
    int? mixedPort,
    SpeedTestOutbound? Function(String host)? resolveOutbound,
    required void Function(SpeedTestState state) onProgress,
  }) async {
    _cancelled = false;
    final streams = settings.multiThread
        ? SpeedTestSettingsExt.multiThreadStreams
        : 1;
    final durationSec = settings.duration.clamp(3, 30);
    final client = _createClient(direct: direct, mixedPort: mixedPort);
    final metaClient = _createClient(
      direct: direct,
      mixedPort: mixedPort,
      autoUncompress: true,
    );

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
      final exitData = await _fetchExitInfo(metaClient);
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }
      final endpoints = await _resolveEndpoints(
        metaClient,
        settings,
        direct: direct,
        mixedPort: mixedPort,
        colo: exitData.colo,
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      SpeedTestOutbound? currentOutbound() =>
          state.outbound ?? resolveOutbound?.call(endpoints.server.host);

      state = state.copyWith(
        exitIp: exitData.ip,
        exitInfo: exitData.info,
        outbound: currentOutbound(),
        server: endpoints.server,
        phase: SpeedTestPhase.latency,
        progress: 0.05,
      );
      onProgress(state);

      final (latencyMs, jitterMs) = await _measureLatency(
        metaClient,
        endpoints.latencyUrl,
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      state = state.copyWith(
        latency: latencyMs,
        jitter: jitterMs,
        outbound: currentOutbound(),
        phase: SpeedTestPhase.download,
        progress: 0.1,
      );
      onProgress(state);

      final downloadRes = await _measureDownload(
        client: client,
        probeClient: metaClient,
        url: endpoints.downloadUrl,
        latencyUrl: endpoints.latencyUrl,
        streams: streams,
        duration: Duration(seconds: durationSec),
        onSample: (bps, fraction, totalBytes, loadedMs) {
          if (_cancelled) return;
          state = state.copyWith(
            phase: SpeedTestPhase.download,
            speed: bps,
            download: bps,
            bytes: totalBytes,
            downloadLatency: loadedMs > 0 ? loadedMs : state.downloadLatency,
            outbound: currentOutbound(),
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
        downloadLatency: downloadRes.loadedLatency > 0
            ? downloadRes.loadedLatency
            : state.downloadLatency,
        speed: 0,
        bytes: downloadRes.bytes,
        outbound: currentOutbound(),
        phase: SpeedTestPhase.upload,
        progress: 0.55,
      );
      onProgress(state);

      final uploadRes = await _measureUpload(
        client: client,
        probeClient: metaClient,
        url: endpoints.uploadUrl,
        latencyUrl: endpoints.latencyUrl,
        streams: streams,
        duration: Duration(seconds: durationSec),
        baseBytes: downloadRes.bytes,
        onSample: (bps, fraction, totalBytes, loadedMs) {
          if (_cancelled) return;
          state = state.copyWith(
            phase: SpeedTestPhase.upload,
            speed: bps,
            upload: bps,
            bytes: totalBytes,
            uploadLatency: loadedMs > 0 ? loadedMs : state.uploadLatency,
            outbound: currentOutbound(),
            progress: 0.55 + 0.45 * fraction,
          );
          onProgress(state);
        },
      );
      if (_cancelled) {
        return state.copyWith(phase: SpeedTestPhase.done, error: 'cancelled');
      }

      final dlLat = downloadRes.loadedLatency > 0
          ? downloadRes.loadedLatency
          : state.downloadLatency;
      final ulLat = uploadRes.loadedLatency > 0
          ? uploadRes.loadedLatency
          : state.uploadLatency;
      final loadedSamples = [
        if (dlLat > 0) dlLat,
        if (ulLat > 0) ulLat,
      ];
      final rpm = loadedSamples.isEmpty
          ? 0
          : (60000 /
                    (loadedSamples.reduce((a, b) => a + b) /
                        loadedSamples.length))
                .round();

      final finalState = state.copyWith(
        phase: SpeedTestPhase.done,
        progress: 1.0,
        speed: 0,
        download: downloadRes.bps,
        upload: uploadRes.bps,
        downloadLatency: dlLat,
        uploadLatency: ulLat,
        rpm: rpm,
        outbound: currentOutbound(),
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
      _disposeClient(metaClient);
    }
  }

  Future<void> _touchEndpoint(HttpClient client, Uri url) async {
    try {
      final req = await client.getUrl(url).timeout(const Duration(seconds: 4));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 4));
      await resp.drain<void>().timeout(
        const Duration(seconds: 2),
        onTimeout: () {},
      );
    } catch (_) {}
  }

  Future<({String ip, Map<String, dynamic>? info, String colo})> _fetchExitInfo(
    HttpClient client,
  ) async {
    // 1. Cloudflare speed meta (returns IP + country + city + ISP + colo).
    try {
      final req = await client
          .getUrl(Uri.parse('https://speed.cloudflare.com/meta'))
          .timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 5));
        final json = jsonDecode(body);
        if (json is Map) {
          final ip = '${json['clientIp'] ?? ''}'.trim();
          final country = '${json['country'] ?? ''}'.trim();
          final city = '${json['city'] ?? ''}'.trim();
          final org = '${json['asOrganization'] ?? ''}'.trim();
          final colo = '${json['colo'] ?? ''}'.trim();
          if (ip.isNotEmpty) {
            return (
              ip: ip,
              info: <String, dynamic>{
                if (country.isNotEmpty) 'countryCode': country,
                if (city.isNotEmpty) 'city': city,
                if (org.isNotEmpty) 'org': org,
              },
              colo: colo,
            );
          }
        }
      } else {
        await resp.drain<void>();
      }
    } catch (_) {}

    // 2. Fallback: Cloudflare cdn-cgi/trace.
    try {
      final req = await client
          .getUrl(Uri.parse('https://www.cloudflare.com/cdn-cgi/trace'))
          .timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 5));
      final map = <String, String>{};
      for (final line in body.split('\n')) {
        final idx = line.indexOf('=');
        if (idx > 0) {
          map[line.substring(0, idx).trim()] = line.substring(idx + 1).trim();
        }
      }
      final ip = map['ip'] ?? '';
      if (ip.isNotEmpty) {
        final loc = map['loc'] ?? '';
        return (
          ip: ip,
          info: loc.isNotEmpty ? <String, dynamic>{'countryCode': loc} : null,
          colo: map['colo'] ?? '',
        );
      }
    } catch (_) {}

    // 3. Fallback: api.ip.sb/geoip.
    try {
      final req = await client
          .getUrl(Uri.parse('https://api.ip.sb/geoip'))
          .timeout(const Duration(seconds: 5));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode == 200) {
        final body = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 5));
        final json = jsonDecode(body);
        if (json is Map) {
          final ip = '${json['ip'] ?? ''}'.trim();
          final country = '${json['country_code'] ?? ''}'.trim();
          final city = '${json['city'] ?? ''}'.trim();
          final org = '${json['isp'] ?? json['organization'] ?? ''}'.trim();
          if (ip.isNotEmpty) {
            return (
              ip: ip,
              info: <String, dynamic>{
                if (country.isNotEmpty) 'countryCode': country,
                if (city.isNotEmpty) 'city': city,
                if (org.isNotEmpty) 'org': org,
              },
              colo: '',
            );
          }
        }
      } else {
        await resp.drain<void>();
      }
    } catch (_) {}

    return (ip: '', info: null, colo: '');
  }

  Future<_Endpoints> _resolveEndpoints(
    HttpClient client,
    SpeedTestSettings settings, {
    required bool direct,
    int? mixedPort,
    String colo = '',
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
          server: SpeedTestServer(
            host: 'speed.cloudflare.com',
            colo: colo,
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

  Future<double?> _singleLatencyProbe(HttpClient client, Uri url) async {
    final sw = Stopwatch()..start();
    try {
      final req = await client.getUrl(url).timeout(const Duration(seconds: 4));
      req.headers.set(HttpHeaders.userAgentHeader, browserUa);
      final resp = await req.close().timeout(const Duration(seconds: 4));
      sw.stop();
      await resp.drain<void>().timeout(
        const Duration(seconds: 1),
        onTimeout: () {},
      );
      return sw.elapsedMicroseconds / 1000.0;
    } catch (_) {
      return null;
    }
  }

  double _medianOf(List<double> samples) {
    if (samples.isEmpty) return 0.0;
    final sorted = List<double>.of(samples)..sort();
    return sorted[sorted.length ~/ 2];
  }

  Future<({double bps, int bytes, double loadedLatency})> _measureDownload({
    required HttpClient client,
    required HttpClient probeClient,
    required Uri url,
    required Uri latencyUrl,
    required int streams,
    required Duration duration,
    required void Function(
      double bps,
      double fraction,
      int totalBytes,
      double loadedLatency,
    )
    onSample,
  }) async {
    final sw = Stopwatch()..start();
    final deadline = DateTime.now().add(duration);
    var totalBytes = 0;
    var lastBytes = 0;
    var lastUs = 0;
    var stopWorkers = false;
    final loadedSamples = <double>[];

    final ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled || stopWorkers) return;
      final nowUs = sw.elapsedMicroseconds;
      final deltaUs = nowUs - lastUs;
      final deltaBytes = totalBytes - lastBytes;
      if (deltaUs > 0) {
        final instantBps = (deltaBytes * 8.0) / (deltaUs / 1e6);
        final fraction = (sw.elapsedMilliseconds / duration.inMilliseconds)
            .clamp(0.0, 1.0);
        onSample(instantBps, fraction, totalBytes, _medianOf(loadedSamples));
      }
      lastBytes = totalBytes;
      lastUs = nowUs;
    });

    Future<void> latencySampler() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        final ms = await _singleLatencyProbe(probeClient, latencyUrl);
        if (ms != null && ms > 0 && !stopWorkers) {
          loadedSamples.add(ms);
        }
        if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    }

    Future<void> worker() async {
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        try {
          final req = await client.getUrl(url).timeout(_connectTimeout);
          req.headers.set(HttpHeaders.userAgentHeader, browserUa);
          final resp = await req.close().timeout(_connectTimeout);
          await for (final chunk in resp) {
            totalBytes += chunk.length;
            if (_cancelled ||
                stopWorkers ||
                !DateTime.now().isBefore(deadline)) {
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
      await Future.wait([
        ...List.generate(math.max(1, streams), (_) => worker()),
        latencySampler(),
      ]).timeout(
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
    return (
      bps: avgBps,
      bytes: totalBytes,
      loadedLatency: _medianOf(loadedSamples),
    );
  }

  Future<({double bps, int bytes, double loadedLatency})> _measureUpload({
    required HttpClient client,
    required HttpClient probeClient,
    required Uri url,
    required Uri latencyUrl,
    required int streams,
    required Duration duration,
    required int baseBytes,
    required void Function(
      double bps,
      double fraction,
      int totalBytes,
      double loadedLatency,
    )
    onSample,
  }) async {
    final sw = Stopwatch()..start();
    final deadline = DateTime.now().add(duration);
    var uploadedBytes = 0;
    var lastBytes = 0;
    var lastUs = 0;
    var stopWorkers = false;
    final loadedSamples = <double>[];

    final ticker = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (_cancelled || stopWorkers) return;
      final nowUs = sw.elapsedMicroseconds;
      final deltaUs = nowUs - lastUs;
      final deltaBytes = uploadedBytes - lastBytes;
      if (deltaUs > 0) {
        final instantBps = (deltaBytes * 8.0) / (deltaUs / 1e6);
        final fraction = (sw.elapsedMilliseconds / duration.inMilliseconds)
            .clamp(0.0, 1.0);
        onSample(
          instantBps,
          fraction,
          baseBytes + uploadedBytes,
          _medianOf(loadedSamples),
        );
      }
      lastBytes = uploadedBytes;
      lastUs = nowUs;
    });

    Future<void> latencySampler() async {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        final ms = await _singleLatencyProbe(probeClient, latencyUrl);
        if (ms != null && ms > 0 && !stopWorkers) {
          loadedSamples.add(ms);
        }
        if (_cancelled || stopWorkers || !DateTime.now().isBefore(deadline)) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 900));
      }
    }

    Future<void> worker() async {
      while (!_cancelled && !stopWorkers && DateTime.now().isBefore(deadline)) {
        try {
          final req = await client.postUrl(url).timeout(_connectTimeout);
          req.headers.set(HttpHeaders.userAgentHeader, browserUa);
          req.headers.contentType = ContentType.binary;
          req.contentLength = _uploadChunkSize * 4;
          for (var i = 0; i < 4; i++) {
            if (_cancelled ||
                stopWorkers ||
                !DateTime.now().isBefore(deadline)) {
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
      await Future.wait([
        ...List.generate(math.max(1, streams), (_) => worker()),
        latencySampler(),
      ]).timeout(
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
    return (
      bps: avgBps,
      bytes: baseBytes + uploadedBytes,
      loadedLatency: _medianOf(loadedSamples),
    );
  }
}
