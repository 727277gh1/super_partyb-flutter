/// `OverviewApi.meOverview` 的契约测试。
///
/// 真源：`super_partyb/apps/go-api/internal/server/me_overview.go`
/// （`registerMeOverviewRoutes` 挂在 `router.go` 的 `/me` 组下）与
/// `docs/api-contract.md` §5.7.2。
library;

import 'dart:convert';
import 'dart:io';

import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:test/test.dart';

class _Recorder {
  _Recorder(this.server, this.paths);
  final HttpServer server;
  final List<String> paths;
  String get baseUrl => 'http://127.0.0.1:${server.port}';
  Future<void> close() => server.close(force: true);
}

Future<_Recorder> _start(Object body, {int statusCode = 200}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final paths = <String>[];
  server.listen((req) async {
    paths.add(req.uri.path);
    await utf8.decoder.bind(req).join();
    req.response
      ..statusCode = statusCode
      ..headers.contentType = ContentType.json
      ..write(body is String ? body : jsonEncode(body));
    await req.response.close();
  });
  return _Recorder(server, paths);
}

Map<String, dynamic> _payload() => {
  'generated_at': '2026-12-30T10:00:00Z',
  'attention': {
    'total': 4,
    'counts': {'confirmation': 2, 'failed_turn': 1, 'task_issue': 1},
    'items': [
      {
        'kind': 'failed_turn',
        'group_id': 'g2',
        'group_title': '工作 g2',
        'turn_id': 't9',
        'created_at': '2026-12-30T09:00:00Z',
      },
      {
        'kind': 'confirmation',
        'group_id': 'g1',
        'confirmation_id': 'c1',
        'turn_id': 't1',
        'title': '需要确认',
        'created_at': '2026-12-30T08:00:00Z',
      },
    ],
    'truncated': false,
  },
  'works': {'total': 12, 'active': 3, 'with_issues': 2},
  'completed_turns': {'days': 7, 'count': 14, 'previous': 12, 'delta': 2},
};

void main() {
  test('路径是 /me/overview 并解析权威计数', () async {
    final rec = await _start(_payload());
    addTearDown(rec.close);

    final overview = await OverviewApi(createDio(baseUrl: rec.baseUrl))
        .meOverview();

    expect(rec.paths, ['/me/overview']);
    expect(overview, isNotNull);
    expect(overview!.attentionTotal, 4);
    expect(overview.confirmationCount, 2);
    expect(overview.failedTurnCount, 1);
    expect(overview.taskIssueCount, 1);
    expect(overview.worksTotal, 12);
    expect(overview.worksActive, 3);
    expect(overview.worksWithIssues, 2);
    expect(overview.completedDays, 7);
    expect(overview.completedCount, 14);
    expect(overview.completedDelta, 2);
    expect(overview.attentionItems, hasLength(2));
    expect(overview.attentionItems.first.kind, 'failed_turn');
    expect(overview.attentionItems.first.turnId, 't9');
    expect(overview.attentionItems[1].confirmationId, 'c1');
    expect(overview.generatedAt.isUtc, isFalse, reason: '模型转本地时区展示');
  });

  test('404（旧服务端没有该端点）归一成 null，由调用方退回窗口推断', () async {
    final rec = await _start({'error': 'not found'}, statusCode: 404);
    addTearDown(rec.close);

    final overview = await OverviewApi(createDio(baseUrl: rec.baseUrl))
        .meOverview();
    expect(overview, isNull);
  });

  test('响应缺必需段或 generated_at 抛 ParseError（不编造 0）', () async {
    final missing = await _start({'generated_at': '2026-12-30T10:00:00Z'});
    addTearDown(missing.close);
    await expectLater(
      OverviewApi(createDio(baseUrl: missing.baseUrl)).meOverview(),
      throwsA(isA<ParseError>()),
    );

    final noTime = _payload()..remove('generated_at');
    final noTimeRec = await _start(noTime);
    addTearDown(noTimeRec.close);
    await expectLater(
      OverviewApi(createDio(baseUrl: noTimeRec.baseUrl)).meOverview(),
      throwsA(isA<ParseError>()),
    );
  });
}
