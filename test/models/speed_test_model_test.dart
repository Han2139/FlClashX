import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('SpeedTestSettings normalizes http1 to http2 and builds params', () {
    const settings = SpeedTestSettings(
      provider: SpeedTestProvider.cloudflare,
      protocol: SpeedTestProtocol.http1,
      duration: 15,
      multiThread: true,
      useSystemDns: true,
    );
    final normalized = settings.normalized;
    expect(normalized.protocol, SpeedTestProtocol.http2);
    final params = normalized.toParams('HK-01');
    expect(params['provider'], 'cloudflare');
    expect(params['proxy'], 'HK-01');
    expect(params['protocol'], 'h2');
    expect(params['streams'], 8);
    expect(params['duration'], 15);
    expect(params['use-system-dns'], true);
  });

  test('SpeedTestState parses Core JSON payload', () {
    final state = SpeedTestState.fromJson({
      'provider': 'apple',
      'protocol': 'h3',
      'fallback': false,
      'exit-ip': '1.2.3.4',
      'streams': 8,
      'duration': 10,
      'phase': 'done',
      'progress': 1.0,
      'download': 520000000.0,
      'upload': 210000000.0,
      'latency': 22.5,
      'jitter': 1.8,
      'download-latency': 34.0,
      'upload-latency': 41.0,
      'rpm': 1800,
      'bytes': 650000000,
    });
    expect(state.isFinished, true);
    expect(state.protocolLabel, 'HTTP/3 (QUIC)');
    expect(state.exitIp, '1.2.3.4');
    expect(state.rpm, 1800);
  });
}
