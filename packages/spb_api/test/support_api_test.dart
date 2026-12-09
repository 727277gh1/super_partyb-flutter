import 'package:dio/dio.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:spb_api/spb_api.dart';
import 'package:spb_core/spb_core.dart';
import 'package:test/test.dart';

void main() {
  late Dio dio;
  late DioAdapter adapter;
  late SupportApi api;

  setUp(() {
    dio = createDio(baseUrl: 'https://api.test/pba');
    adapter = DioAdapter(dio: dio);
    api = SupportApi(dio);
  });

  final supportCase = <String, dynamic>{
    'case_ref': 'case-1',
    'subject': '页面无法打开',
    'description': '打开工作区时提示超时',
    'status': 'queued',
    'created_at': '2026-11-28T03:00:00Z',
    'updated_at': '2026-11-28T03:00:00Z',
  };

  test('list parses user-scoped cases and optional incident status', () async {
    adapter.onGet(
      '/me/support/cases',
      (server) => server.reply(200, {
        'items': [
          {...supportCase, 'incident_status': 'resolved'},
        ],
      }),
    );

    final items = await api.list();
    expect(items, hasLength(1));
    expect(items.single.caseRef, 'case-1');
    expect(items.single.incidentStatus, 'resolved');
    expect(items.single.createdAt.toUtc(), DateTime.utc(2026, 11, 28, 3));
  });

  test('确认使用详情返回的答复版本', () async {
    adapter.onGet(
      '/me/support/cases/case-1',
      (server) => server.reply(200, {
        ...supportCase,
        'assistant': {'state': 'answered', 'answer_revision': 'message:7'},
      }),
    );
    adapter.onPost(
      '/me/support/cases/case-1/resolution',
      (server) => server.reply(200, {'case_ref': 'case-1', 'status': 'closed'}),
      data: {'verdict': 'resolved', 'answer_revision': 'message:7'},
    );
    final detail = await api.get('case-1');
    final result = await api.resolve(
      detail.caseRef,
      resolved: true,
      answerRevision: detail.assistant!.answerRevision,
    );
    expect(result.status, 'closed');
  });

  test('non-2xx responses remain errors', () async {
    adapter.onGet(
      '/me/support/cases',
      (server) => server.reply(503, {'error': 'support_unavailable'}),
    );
    await expectLater(api.list(), throwsA(isA<HttpError>()));
  });
}
